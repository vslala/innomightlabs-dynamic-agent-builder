import AgentKit
import XCTest
@testable import Aura

/// Answers from a script and keeps what it was sent.
private final class ScriptedChat: TextChat, @unchecked Sendable {
    var replies: [String]
    private(set) var sent: [(message: String, conversation: String)] = []

    init(_ replies: [String]) { self.replies = replies }

    func reply(to message: String, in conversation: String) async throws -> String {
        sent.append((message, conversation))
        return replies.isEmpty ? "Done." : replies.removeFirst()
    }
}

@MainActor
final class TextToolSessionTests: XCTestCase {
    private var ran: [JSONValue] = []

    private func session(_ chat: ScriptedChat, finished: String? = nil) -> TextToolSession {
        let echo = AuraTool("echo", "Says it back.", properties: ["text": ["type": "string"]]) { [unowned self] arguments in
            ran.append(arguments)
            return .text("heard \(arguments["text"]?.string ?? "")")
        }
        let ask = AuraTool("ask_user", "Asks.") { _ in .text("Asked.") }
        var pending = finished
        return TextToolSession(
            chat: chat, tools: MCPProtocol(tools: [echo, ask], instructions: ""), instructions: "Make videos.",
            conversation: "c1"
        ) {
            defer { pending = nil }
            return pending
        }
    }

    private func said(_ session: TextToolSession, _ message: String) async throws -> String {
        var text = ""
        for try await event in session.send(AgentPrompt(message)) {
            if case .text(let chunk) = event { text += chunk }
        }
        return text
    }

    func testRunsWhatIsAskedForAndSendsTheResultBackUntilAReplyAsksForNothing() async throws {
        let chat = ScriptedChat([
            "On it.\n```aura\n{\"tool\": \"echo\", \"arguments\": {\"text\": \"one\"}}\n```",
            "All made.",
        ])
        let session = session(chat, finished: "job-1 done: filmed")

        let text = try await said(session, "Make a video")

        XCTAssertEqual(text, "On it.All made.")
        XCTAssertEqual(ran, [["text": "one"]])
        XCTAssertEqual(chat.sent.map(\.conversation), ["c1", "c1"])
        XCTAssertTrue(chat.sent[0].message.contains("Make videos."))
        XCTAssertTrue(chat.sent[0].message.contains("### echo"))
        XCTAssertTrue(chat.sent[0].message.hasSuffix("Make a video"))
        XCTAssertTrue(chat.sent[1].message.contains("heard one"), chat.sent[1].message)
        XCTAssertTrue(chat.sent[1].message.contains("job-1 done: filmed"), chat.sent[1].message)

        _ = try await said(session, "Again")
        XCTAssertEqual(chat.sent.last?.message, "Again", "the tools are described once")
    }

    func testAskingThePersonEndsTheTurn() async throws {
        let chat = ScriptedChat(["```aura\n{\"tool\": \"ask_user\", \"arguments\": {}}\n```", "Should not be asked."])

        _ = try await said(session(chat), "Make a video")

        XCTAssertEqual(chat.sent.count, 1)
    }

    func testReadsCallsHoweverTheyAreWrittenAndLeavesOtherCodeAlone() {
        let two = ToolRequests("A\n```json\n{\"tool\":\"a\"}\n```\nB\n```aura\n{\"tool\":\"use_tool\",\"arguments\":{\"name\":\"b\"}}\n```")
        XCTAssertEqual(two.calls.map(\.name), ["a", "b"])
        XCTAssertEqual(two.said, "A\n\nB")
        XCTAssertEqual(ToolRequests("{\"tool\":\"bare\"}").calls.map(\.tool), ["bare"])
        XCTAssertNotNil(ToolRequests("```aura\n{not json}\n```").problem)
        let code = ToolRequests("Like this:\n```json\n{\"name\": 1}\n```")
        XCTAssertTrue(code.calls.isEmpty)
        XCTAssertTrue(code.said.contains("\"name\""))
    }
}
