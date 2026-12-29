import AgentKit
import XCTest
@testable import Aura

final class StoryboardDraftTests: XCTestCase {
    private func storyboard(_ steps: [JSONValue]) -> JSONValue {
        ["title": "Tour", "start_url": "https://example.com/", "intro": "Hello.", "steps": .array(steps)]
    }

    private func spec(_ steps: [JSONValue]) throws -> DemoSpec {
        try StoryboardDraft.parse(storyboard(steps)).spec(id: UUID(), origins: ["https://auth.example.com"])
    }

    func testBecomesASpecThatMayVisitWhatWasExplored() throws {
        let spec = try spec([
            ["action": "click", "target": ["role": "link", "name": "Sign in"], "say": "Sign in.", "zoom": true],
            ["action": "sign_in", "done_when": ["visible": ["css": "nav"]]],
            ["action": "scroll", "y": 400],
        ])

        XCTAssertEqual(spec.allowedOrigins, ["https://auth.example.com", "https://example.com"])
        XCTAssertEqual(spec.steps.map(\.id), ["s1", "s2", "s3"])
        XCTAssertEqual(spec.steps[0].zoom, .target)
        XCTAssertEqual(spec.steps[0].emphasis, .ripple)
        XCTAssertEqual(spec.steps[1].action, .signIn(doneWhen: Expectation(visible: .init(css: "nav"))))
        XCTAssertEqual(NarrationPlan.items(for: spec).map(\.text), ["Hello.", "Sign in."])
    }

    func testSaysWhatIsWrongSoTheAgentCanFixIt() {
        let cases: [([JSONValue], String)] = [
            ([["action": "click"]], "Step 1 (click) needs a target."),
            ([["action": "dance"]], "Step 1: there is no action dance."),
            ([["action": "wait", "second": 2]], "Step 1 has no field second."),
            ([["action": "sign_in", "say": "Now.", "done_when": ["url": "/x"]]],
             "Step 1: signing in is not filmed, so put its line on the step before or after."),
            ([], "A storyboard needs at least one step."),
        ]
        for (steps, message) in cases {
            XCTAssertThrowsError(try spec(steps)) { XCTAssertEqual($0.localizedDescription, message) }
        }
    }
}

final class ProjectStoreTests: XCTestCase {
    func testProjectsAndTheirConversationsSurviveARelaunch() throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-projects-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.root) }
        var project = try store.create(title: "First")
        project.visitedOrigins = ["https://example.com"]
        try store.save(project)
        try store.save([ChatItem(content: .user("hi"))], for: project.id)

        let reopened = ProjectStore(root: store.root)

        XCTAssertEqual(reopened.list(), [project])
        XCTAssertEqual(reopened.messages(project.id).map(\.content), [.user("hi")])
        XCTAssertTrue(FileManager.default.fileExists(atPath: reopened.workspace(project.id).path))
        try reopened.delete(project.id)
        XCTAssertTrue(reopened.list().isEmpty)
    }
}

@MainActor
final class ProjectSessionTests: XCTestCase {
    /// An agent that says something, uses an Aura tool, and asks to run a command of its own.
    private final class FakeAgent: AgentBackend, AgentSession, @unchecked Sendable {
        let id = "fake", displayName = "Fake"
        let resumeToken: String? = "session-1"
        private(set) var answers: [String: String?] = [:]
        private(set) var opened: [SessionRequest] = []
        private let lock = NSLock()

        func readiness() async -> AgentReadiness { .ready }
        func signIn() async throws {}
        func openSession(_ request: SessionRequest) async throws -> any AgentSession {
            lock.withLock { opened.append(request) }
            return self
        }
        func cancel() async {}
        func close() async {}

        private func record(_ key: String, _ choice: String?) { lock.withLock { answers[key] = choice } }

        func send(_ prompt: AgentPrompt) -> AsyncThrowingStream<AgentEvent, Error> {
            let options = [PermissionRequest.Option(id: "once", name: "Allow", kind: "allow_once"),
                           PermissionRequest.Option(id: "no", name: "Reject", kind: "reject_once")]
            return AsyncThrowingStream { continuation in
                Task {
                    continuation.yield(.text("Exploring "))
                    continuation.yield(.text("now."))
                    continuation.yield(.tool(ToolActivity(id: "t1", title: "MCP: tool", status: "pending")))
                    continuation.yield(.tool(ToolActivity(id: "t1", title: "aura: browser_open", status: nil)))
                    continuation.yield(.permission(PermissionRequest(
                        title: "aura-browser_open", tool: .init(server: "aura", name: "browser_open"), detail: "", options: options,
                        answer: { [weak self] in self?.record("aura", $0) })))
                    continuation.yield(.permission(PermissionRequest(
                        title: "Run rm", detail: "rm -rf /", options: options,
                        answer: { [weak self] in self?.record("shell", $0) })))
                    continuation.yield(.tool(ToolActivity(id: "t1", title: nil, status: "completed")))
                    continuation.yield(.finished(.endTurn))
                    continuation.finish()
                }
            }
        }
    }

    private var store: ProjectStore!

    override func setUp() async throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-session-\(UUID().uuidString)"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: store.root)
    }

    private func session(_ agent: FakeAgent) throws -> ProjectSession {
        let project = try store.create(title: StudioModel.untitled)
        let store = store!
        return ProjectSession(
            project: project, store: store, backend: { agent },
            makeToolbox: { current in
                StudioToolbox(
                    project: current, store: store,
                    producer: VideoProducer(engine: BrowserEngineInstaller(), recorder: RecordingController(), vault: FakeVault()),
                    vault: FakeVault(),
                    explorer: BrowserExplorer(profile: store.browserProfile(project.id)) { throw BrowserHostError.unavailable }
                )
            },
            changed: { _ in }
        )
    }

    func testAllowsAurasToolsAndAsksThePersonAboutAnythingElse() async throws {
        let agent = FakeAgent()
        let session = try session(agent)

        session.send("Make a tour of example.com")
        for _ in 0..<200 where session.isWorking { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(agent.answers["aura"], "once")
        XCTAssertNil(agent.answers["shell"] ?? nil, "never answered for the person")
        XCTAssertEqual(session.items.map(\.content), [
            .user("Make a tour of example.com"),
            .agent("Exploring now."),
            .activity(toolID: "t1", title: "aura: browser_open", status: "completed"),
        ])
        XCTAssertEqual(session.project.title, "Make a tour of example.com")
        XCTAssertEqual(session.project.agentSession, "session-1")
        XCTAssertEqual(store.messages(session.project.id), session.items)
        XCTAssertEqual(agent.opened.first?.mcpServers.map(\.name), ["aura"])
        XCTAssertTrue(agent.opened.first?.instructions?.contains("director") ?? false)
        await session.close()
    }
}
