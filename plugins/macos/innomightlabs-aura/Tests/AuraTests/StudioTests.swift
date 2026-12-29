import AgentKit
import AVFoundation
import XCTest
@testable import Aura

final class SceneScriptTests: XCTestCase {
    private func script(_ steps: [JSONValue]) -> JSONValue {
        ["scene": "opening", "name": "Opening", "start_url": "https://example.com/", "intro": "Hello.",
         "steps": .array(steps)]
    }

    private func spec(_ steps: [JSONValue]) throws -> DemoSpec {
        try SceneScript.parse(script(steps)).spec(id: UUID(), origins: ["https://auth.example.com"])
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
            ([], "A scene needs at least one step."),
        ]
        for (steps, message) in cases {
            XCTAssertThrowsError(try spec(steps)) { XCTAssertEqual($0.localizedDescription, message) }
        }
    }

    func testASceneIdNamesAFolderSoItIsPlain() {
        var value = script([["action": "wait", "seconds": 1]])
        guard case .object(var object) = value else { return XCTFail("not an object") }
        object["scene"] = "../Escape"
        value = .object(object)

        XCTAssertThrowsError(try SceneScript.parse(value))
    }

    func testReadsAsWhatHappensAndWhatIsSaid() throws {
        let parsed = try SceneScript.parse(script([
            ["action": "click", "target": ["role": "link", "name": "Sign in"], "say": "Sign in here.", "zoom": true],
        ]))

        XCTAssertEqual(parsed.markdown(number: 2), """
        # Scene 2: Opening

        Starts at https://example.com/

        > Hello.

        1. Click “Sign in” (zoom in)
           > Sign in here.

        """)
    }
}

final class SceneStoreTests: XCTestCase {
    private var store: ProjectStore!
    private var project: UUID!

    override func setUpWithError() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-scenes-\(UUID().uuidString)"))
        project = try store.create(title: "Tour").id
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: store.root)
    }

    private func add(_ id: String) throws {
        let scene = VideoScene(id: id, name: id, order: store.scenes(project).count + 1)
        try store.save(scene, in: project)
        try store.saveScript(
            SceneScript(scene: id, name: id, start_url: URL(string: "https://example.com/")!, steps: []),
            of: scene, in: project)
    }

    private var folders: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.scenesFolder(project).path)) ?? []).sorted()
    }

    func testEachSceneHasItsOwnFolderOfScriptsAndVideos() throws {
        try add("opening")

        let scene = store.folder(of: store.scenes(project)[0], in: project)
        XCTAssertEqual(folders, ["scene_01_opening"])
        for path in ["scripts/script.md", "scripts/script.json", "videos", "scene.json"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: scene.appendingPathComponent(path).path), path)
        }
    }

    func testReorderingAndDeletingRenumbersTheFolders() throws {
        try add("a")
        try add("b")
        try add("c")

        try store.reorder(["c", "a", "b"], in: project)
        XCTAssertEqual(folders, ["scene_01_c", "scene_02_a", "scene_03_b"])
        XCTAssertEqual(store.scenes(project).map(\.id), ["c", "a", "b"])
        let script = try String(contentsOf: store.scriptURL(of: store.scenes(project)[0], in: project), encoding: .utf8)
        XCTAssertTrue(script.hasPrefix("# Scene 1: c"))

        try store.delete(store.scenes(project)[1], in: project)
        XCTAssertEqual(folders, ["scene_01_c", "scene_02_b"])
        XCTAssertThrowsError(try store.reorder(["c"], in: project))
    }
}

final class VideoStitcherTests: XCTestCase {
    func testCaptionsMoveByTheLengthOfTheScenesBeforeThem() {
        let first = "1\n00:00:00,500 --> 00:00:01,000\nHello.\n"
        let second = "1\n00:00:01,000 --> 00:00:02,000\nBye.\n"

        XCTAssertEqual(
            VideoStitcher.mergedSubtitles([(first, 0), (second, 61)]),
            "1\n00:00:00,500 --> 00:00:01,000\nHello.\n\n2\n00:01:02,000 --> 00:01:03,000\nBye.\n")
    }

    func testJoinsScenesEndToEnd() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aura-stitch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = [folder.appendingPathComponent("a.mp4"), folder.appendingPathComponent("b.mp4")]
        try await TestMedia.writeVideo(to: files[0], seconds: 1)
        try await TestMedia.writeVideo(to: files[1], seconds: 2)

        try Data("1\n00:00:00,000 --> 00:00:00,500\nHi.\n".utf8)
            .write(to: folder.appendingPathComponent("b.srt"))
        let output = folder.appendingPathComponent("videos/video-1.mp4")

        // Neither has sound.
        try await VideoStitcher.export(files, to: output)

        let total = try await AVURLAsset(url: output).load(.duration)
        XCTAssertEqual(total.seconds, 3, accuracy: 0.2)
        let captions = try String(contentsOf: output.deletingPathExtension().appendingPathExtension("srt"), encoding: .utf8)
        XCTAssertEqual(captions, "1\n00:00:01,000 --> 00:00:01,500\nHi.\n")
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

    private struct NoVoice: Error {}

    private func session(_ agent: FakeAgent) throws -> ProjectSession {
        let project = try store.create(title: StudioModel.untitled)
        let store = store!
        return ProjectSession(
            project: project, store: store, takes: TakeLibrary(speech: SpeechEngineHub()), backend: { agent },
            makeToolbox: { current, takes in
                StudioToolbox(
                    project: current, store: store,
                    // Recording stops at the voice, before any real browser could open.
                    producer: VideoProducer(
                        engine: BrowserEngineInstaller(), recorder: RecordingController(), vault: FakeVault(),
                        voice: { throw NoVoice() }, isScreenLocked: { false }),
                    vault: FakeVault(),
                    explorer: BrowserExplorer(profile: store.browserProfile(project.id)) { throw BrowserHostError.unavailable },
                    takes: takes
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
        ])
        XCTAssertEqual(session.project.title, "Make a tour of example.com")
        XCTAssertEqual(session.project.agentSession, "session-1")
        XCTAssertEqual(store.messages(session.project.id), session.items)
        XCTAssertEqual(agent.opened.first?.mcpServers.map(\.name), ["aura"])
        XCTAssertTrue(agent.opened.first?.instructions?.contains("director") ?? false)
        await session.close()
    }

    func testEveryToolCallShowsInTheActionLogWithWhatItWasAbout() async throws {
        let session = try session(FakeAgent())
        let tools = MCPProtocol(tools: session.toolbox.tools, instructions: "") { [toolbox = session.toolbox] in
            toolbox.observe($0, $1)
        }

        _ = await tools.reply(to: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "browser_open", "arguments": ["url": "https://example.com/"]],
        ])

        let entry = try XCTUnwrap(session.toolbox.log.entries.last)
        XCTAssertEqual(entry.title, "Open page")
        XCTAssertEqual(entry.detail, "https://example.com/")
        XCTAssertEqual(entry.status, .failed, "there is no browser in this test")
        XCTAssertEqual(ActivityLog(file: store.folder(session.project.id).appendingPathComponent("activity.json")).entries,
                       session.toolbox.log.entries)
        await session.close()
    }

    func testARecordingThatFailsStillLeavesTheScenesScriptToFix() async throws {
        let session = try session(FakeAgent())
        let tool = try XCTUnwrap(session.toolbox.tools.first { $0.name == "record_scene" })

        _ = try await tool.run(["scene": [
            "scene": "opening", "name": "Opening", "start_url": "https://example.com/",
            "steps": [["action": "wait", "seconds": 1, "say": "Hello."]],
        ]])
        for _ in 0..<200 where session.toolbox.isBusy { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(session.scenes.map(\.id), ["opening"])
        XCTAssertEqual(session.selectedScene, "opening")
        XCTAssertNil(session.scenes.first?.take)
        XCTAssertEqual(session.toolbox.log.entries.last?.status, .failed)
        XCTAssertEqual(session.toolbox.log.entries.last?.title, "Recording scene: Opening")
        await session.close()
    }
}
