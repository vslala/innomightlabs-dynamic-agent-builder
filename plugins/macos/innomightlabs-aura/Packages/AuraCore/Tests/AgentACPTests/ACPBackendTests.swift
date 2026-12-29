import AgentACP
import AgentKit
import XCTest

private struct FakeProvider: ACPProvider {
    let id = "fake"
    let displayName = "Fake"
    var executableCandidates = ["/nowhere/agent", "/usr/bin/python3"]
    var authMethodID = "fake_login"
    let signInHint = "Sign in to Fake."
    var arguments = [Bundle.module.path(forResource: "fake-agent", ofType: "py")!]
    let environmentKeys = ["FAKE_TOKEN"]
    var extensionReply: JSONValue?

    func handle(_ method: String, _ params: JSONValue) async -> JSONValue? { extensionReply }
    func serverTool(of call: JSONValue) -> ToolReference? { CursorProvider().serverTool(of: call) }
}

final class ACPBackendTests: XCTestCase {
    private var workspace: URL!

    override func setUpWithError() throws {
        workspace = FileManager.default.temporaryDirectory.appending(path: "acp-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: workspace)
    }

    private func open(_ provider: FakeProvider = FakeProvider(), instructions: String? = nil,
                      resuming: String? = nil, environment: [String: String] = [:]) async throws -> any AgentSession {
        try await ACPBackend(provider: provider, environment: environment).openSession(
            SessionRequest(workspace: workspace, instructions: instructions, resuming: resuming))
    }

    /// Runs one turn, answering any permission request with `choose`.
    private func run(_ session: any AgentSession, _ text: String,
                     choose: ((PermissionRequest) async -> Void)? = nil) async throws
        -> (text: String, stop: StopReason?, events: [AgentEvent]) {
        var reply = "", stop: StopReason?, events: [AgentEvent] = []
        for try await event in session.send(AgentPrompt(text)) {
            events.append(event)
            switch event {
            case .text(let chunk): reply += chunk
            case .finished(let reason): stop = reason
            case .permission(let request): await choose?(request)
            default: break
            }
        }
        return (reply, stop, events)
    }

    private func report(_ session: any AgentSession) async throws -> JSONValue {
        let reply = try await run(session, "report").text
        return try JSONDecoder().decode(JSONValue.self, from: Data(reply.utf8))
    }

    func testStreamsInOrderAndIgnoresNoiseAndUnknownUpdates() async throws {
        let session = try await open()
        let turn = try await run(session, "hello")
        XCTAssertEqual(turn.text, "Hello")
        XCTAssertEqual(turn.stop, .endTurn)
        XCTAssertEqual(turn.events.count, 4)
        XCTAssertEqual(session.resumeToken, "fake-session")
        await session.close()
    }

    func testHandshakeNeverAuthenticates() async throws {
        let session = try await open()
        let methods = try await report(session)["methods"]?.array?.compactMap(\.string)
        XCTAssertEqual(methods, ["initialize", "session/new", "session/prompt"])
        await session.close()
    }

    func testRunsInTheWorkspaceWithOnlyAllowedEnvironment() async throws {
        let session = try await open(environment: ["FAKE_TOKEN": "t", "UNRELATED_SECRET": "s"])
        let seen = try await report(session)
        let names = seen["env"]?.array?.compactMap(\.string) ?? []
        XCTAssertTrue(names.contains("FAKE_TOKEN"))
        XCTAssertFalse(names.contains("UNRELATED_SECRET"))
        XCTAssertEqual(seen["cwd"]?.string.map { URL(filePath: $0).lastPathComponent }, workspace.lastPathComponent)
        await session.close()
    }

    func testPrefaceIsSentOnlyWithTheFirstPrompt() async throws {
        let session = try await open(instructions: "Be brief.")
        let first = try await report(session)["blocks"]?.array
        let second = try await report(session)["blocks"]?.array
        XCTAssertEqual(first, ["Be brief.", "report"])
        XCTAssertEqual(second, ["report"])
        await session.close()
    }

    func testResumeLoadsTheSessionAndDropsReplayedHistory() async throws {
        let session = try await open(instructions: "Be brief.", resuming: "earlier")
        XCTAssertEqual(session.resumeToken, "earlier")
        let seen = try await report(session)
        XCTAssertTrue(seen["methods"]?.array?.contains("session/load") == true)
        XCTAssertEqual(seen["blocks"]?.array, ["report"])
        await session.close()
    }

    func testPermissionAnswerReachesTheAgent() async throws {
        let session = try await open()
        let turn = try await run(session, "permission") { request in
            XCTAssertEqual(request.detail, #"{"command":"ls"}"#)
            await request.respond(request.options.first?.id)
        }
        XCTAssertEqual(turn.text, "yes")
        await session.close()
    }

    func testAPermissionRequestSaysWhichToolServerTheCallGoesTo() async throws {
        let session = try await open()
        var tools: [ToolReference?] = []
        for command in ["mcp", "mcp-early", "permission"] {
            _ = try await run(session, command) { request in
                tools.append(request.tool)
                await request.respond(request.options.first?.id)
            }
        }
        let look = ToolReference(server: "aura", name: "look")
        XCTAssertEqual(tools, [look, look, nil], "the agent's own tools name no server")
        await session.close()
    }

    func testCursorOnlyReadsAServerFromItsOwnToolCallTitles() {
        let cursor = CursorProvider()
        func tool(_ title: String, _ kind: String) -> ToolReference? {
            cursor.serverTool(of: ["title": .string(title), "kind": .string(kind)])
        }
        XCTAssertEqual(tool("aura-browser_open: browser_open", "other"), ToolReference(server: "aura", name: "browser_open"))
        XCTAssertNil(tool("aura-browser_open: browser_open", "execute"), "a command is never taken for a tool")
        XCTAssertNil(tool("aura-browser_open: rm", "other"))
        XCTAssertNil(tool("Run aura-x: x now", "other"))
    }

    func testCancelAnswersPendingPermissionsAsCancelled() async throws {
        let session = try await open()
        let turn = try await run(session, "cancel") { _ in await session.cancel() }
        XCTAssertEqual(turn.text, "cancelled")
        XCTAssertEqual(turn.stop, .cancelled)
        await session.close()
    }

    func testUnknownAgentRequestIsRefusedUnlessTheProviderHandlesIt() async throws {
        let plain = try await open()
        let refused = try await run(plain, "extension").text
        XCTAssertEqual(refused, "-32601")
        await plain.close()

        let flavoured = try await open(FakeProvider(extensionReply: ["answer": "blue"]))
        let handled = try await run(flavoured, "extension").text
        XCTAssertEqual(handled, #"{"answer": "blue"}"#)
        await flavoured.close()
    }

    func testCrashEndsTheTurnWithAnError() async throws {
        let session = try await open()
        do {
            _ = try await run(session, "crash")
            XCTFail("Expected the turn to fail")
        } catch {
            XCTAssertEqual(error as? AgentError, .disconnected)
        }
        await session.close()
    }

    func testReadiness() async {
        let ready = await ACPBackend(provider: FakeProvider(), environment: [:]).readiness()
        XCTAssertEqual(ready, .ready)

        let signedOut = await ACPBackend(provider: FakeProvider(), environment: [:],
                                         overrides: ["FAKE_SIGNED_OUT": "1"]).readiness()
        XCTAssertEqual(signedOut, .needsSignIn(hint: "Sign in to Fake."))

        let impostor = await ACPBackend(provider: FakeProvider(authMethodID: "other"), environment: [:]).readiness()
        XCTAssertEqual(impostor, .notInstalled)
    }

    /// Spends a little of the signed-in account's usage, so it runs only when asked:
    /// `AURA_LIVE_ACP=1 swift test --filter testLiveCursor`
    func testLiveCursor() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AURA_LIVE_ACP"] == "1")
        let backend = ACPBackend(provider: CursorProvider())
        let readiness = await backend.readiness()
        XCTAssertEqual(readiness, .ready)

        let first = try await backend.openSession(SessionRequest(
            workspace: workspace, instructions: "Answer with a single word and nothing else."))
        _ = try await run(first, "Remember the word KESTREL. Say OK.")
        let token = first.resumeToken
        await first.close()

        let second = try await backend.openSession(SessionRequest(workspace: workspace, resuming: token))
        let answer = try await run(second, "Which word did I ask you to remember?").text
        XCTAssertTrue(answer.uppercased().contains("KESTREL"), answer)
        await second.close()
    }
}
