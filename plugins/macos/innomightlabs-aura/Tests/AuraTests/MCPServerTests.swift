import AgentKit
import XCTest
@testable import Aura

@MainActor
final class MCPServerTests: XCTestCase {
    private func protocolWithEcho() -> MCPProtocol {
        MCPProtocol(tools: [
            AuraTool("echo", "Says it back.", properties: ["text": ["type": "string"]], required: ["text"]) {
                .text($0["text"]?.string ?? "")
            }
        ], instructions: "Be helpful.")
    }

    private func call(_ name: String, _ arguments: JSONValue) async -> JSONValue? {
        await protocolWithEcho().reply(to: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                            "params": ["name": .string(name), "arguments": arguments]])
    }

    func testCallsAToolAndReturnsItsText() async {
        let reply = await call("echo", ["text": "hi"])

        XCTAssertEqual(reply?["result"]?["content"]?.array?.first?["text"]?.string, "hi")
        XCTAssertEqual(reply?["result"]?["isError"]?.bool, false)
    }

    func testRefusesUnknownToolsAndArgumentsWithAnErrorTheAgentCanRead() async {
        let tool = await call("nope", [:])
        let argument = await call("echo", ["txt": "hi"])

        XCTAssertEqual(tool?["result"]?["isError"]?.bool, true)
        XCTAssertEqual(argument?["result"]?["content"]?.array?.first?["text"]?.string, "echo takes no argument named txt. It takes: text.")
    }

    func testNotificationsGetNoReply() async {
        let reply = await protocolWithEcho().reply(to: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        XCTAssertNil(reply)
    }

    /// The whole path an agent takes: Aura run as a bridge, over the socket, into the app.
    func testAnAgentReachesTheToolsThroughTheBridge() async throws {
        let mcp = protocolWithEcho()
        let server = try MCPServer { await mcp.reply(to: $0) }
        defer { server.stop() }
        let config = server.bridge
        let process = Process()
        process.executableURL = URL(fileURLWithPath: config.command)
        process.arguments = config.arguments
        process.environment = config.environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer { process.terminate() }

        input.fileHandleForWriting.write(Data(#"{"jsonrpc":"2.0","id":7,"method":"tools/list"}"#.utf8 + [10]))
        let line = try await Task.detached { () -> Data in
            var data = Data()
            while !data.contains(10) {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                data += chunk
            }
            return data
        }.value
        let reply = try JSONDecoder().decode(JSONValue.self, from: line)

        XCTAssertEqual(reply["id"]?.int, 7)
        XCTAssertEqual(reply["result"]?["tools"]?.array?.first?["name"]?.string, "echo")
    }
}
