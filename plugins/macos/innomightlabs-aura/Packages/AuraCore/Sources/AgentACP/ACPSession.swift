import AgentKit
import Foundation

/// The caller's hold on a session. The agent process runs until `close()`.
struct ACPSessionHandle: AgentSession {
    let resumeToken: String?
    let session: ACPSession
    private let preface: OneShot

    init(resumeToken: String, session: ACPSession, preface: String?) {
        self.resumeToken = resumeToken
        self.session = session
        self.preface = OneShot(preface)
    }

    func send(_ prompt: AgentPrompt) -> AsyncThrowingStream<AgentEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<AgentEvent, Error>.makeStream()
        continuation.onTermination = { [session] reason in
            if case .cancelled = reason { Task { await session.cancel() } }
        }
        Task { await session.prompt(prompt.text, preface: preface, into: continuation) }
        return stream
    }

    func cancel() async { await session.cancel() }
    func close() async { await session.close() }
}

/// A value handed out once.
actor OneShot {
    private var value: String?
    init(_ value: String?) { self.value = value }
    func take() -> String? {
        defer { value = nil }
        return value
    }
}

actor ACPSession: RPCHandler {
    private let peer: JSONRPCPeer
    private let provider: any ACPProvider
    private var sessionID = ""
    /// Set only while a prompt is running. Updates outside a turn, such as history replayed by
    /// `session/load`, are dropped.
    private var turn: AsyncThrowingStream<AgentEvent, Error>.Continuation?
    private var cancelling = false
    private var waiting: [UUID: CheckedContinuation<String?, Never>] = [:]
    /// Which server tool each call in this turn is.
    private var tools: [String: ToolReference] = [:]

    init(peer: JSONRPCPeer, provider: any ACPProvider) {
        self.peer = peer
        self.provider = provider
    }

    func begin(_ sessionID: String) { self.sessionID = sessionID }

    func prompt(_ text: String, preface: OneShot, into continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation) async {
        guard turn == nil else { return continuation.finish(throwing: AgentError.busy) }
        turn = continuation
        cancelling = false
        tools = [:]
        var content: [JSONValue] = []
        if let preface = await preface.take() { content.append(["type": "text", "text": .string(preface)]) }
        content.append(["type": "text", "text": .string(text)])
        do {
            let result = try await peer.call(
                "session/prompt", ["sessionId": .string(sessionID), "prompt": .array(content)])
            continuation.yield(.finished(result["stopReason"]?.string.flatMap(StopReason.init) ?? .endTurn))
            continuation.finish()
        } catch let error as RPCError {
            continuation.finish(throwing: AgentError.refused(code: error.code, message: error.message))
        } catch {
            continuation.finish(throwing: error)
        }
        turn = nil
        releasePermissions()
    }

    func cancel() async {
        guard turn != nil else { return }
        cancelling = true
        await peer.notify("session/cancel", ["sessionId": .string(sessionID)])
        // The protocol requires every pending permission request to be answered `cancelled`.
        releasePermissions()
    }

    func close() async {
        releasePermissions()
        await peer.close()
    }

    func notification(_ method: String, _ params: JSONValue) {
        guard method == "session/update", let turn, let update = params["update"] else { return }
        if let id = update["toolCallId"]?.string, let tool = provider.serverTool(of: update) {
            tools[id] = tool
        }
        guard let event = Self.event(from: update) else { return }
        turn.yield(event)
    }

    func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        if method == "session/request_permission" {
            guard let choice = await ask(params) else { return ["outcome": ["outcome": "cancelled"]] }
            return ["outcome": ["outcome": "selected", "optionId": .string(choice)]]
        }
        if let result = await provider.handle(method, params) { return result }
        throw RPCError.methodNotFound
    }

    private func ask(_ params: JSONValue) async -> String? {
        guard let turn, !cancelling else { return nil }
        let call = params["toolCall"]
        let options = (params["options"]?.array ?? []).compactMap { option -> PermissionRequest.Option? in
            guard let id = option["optionId"]?.string else { return nil }
            return .init(id: id, name: option["name"]?.string ?? id, kind: option["kind"]?.string ?? "")
        }
        let input = call?["rawInput"].flatMap { try? JSONEncoder().encode($0) }
        let key = UUID()
        return await withCheckedContinuation { continuation in
            waiting[key] = continuation
            turn.yield(.permission(PermissionRequest(
                title: call?["title"]?.string ?? "Run a tool",
                tool: call?["toolCallId"]?.string.flatMap { tools[$0] } ?? call.flatMap(provider.serverTool),
                detail: input.map { String(decoding: $0, as: UTF8.self) } ?? "",
                options: options,
                answer: { [weak self] choice in await self?.answer(key, choice) })))
        }
    }

    private func answer(_ key: UUID, _ choice: String?) {
        waiting.removeValue(forKey: key)?.resume(returning: choice)
    }

    private func releasePermissions() {
        waiting.keys.forEach { answer($0, nil) }
    }

    private static func event(from update: JSONValue) -> AgentEvent? {
        let text = update["content"]?["text"]?.string
        switch update["sessionUpdate"]?.string {
        case "agent_message_chunk":
            return text.map(AgentEvent.text)
        case "agent_thought_chunk":
            return text.map(AgentEvent.thought)
        case "plan":
            return .plan((update["entries"]?.array ?? []).compactMap { entry in
                entry["content"]?.string.map { PlanEntry(content: $0, status: entry["status"]?.string ?? "pending") }
            })
        case "tool_call", "tool_call_update":
            return update["toolCallId"]?.string.map {
                .tool(ToolActivity(id: $0, title: update["title"]?.string, status: update["status"]?.string))
            }
        default:
            return nil
        }
    }
}
