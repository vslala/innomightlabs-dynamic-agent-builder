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

        XCTAssertEqual(spec.allowedOrigins, ["https://auth.example.com", "https://example.com", Pages.origin])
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

final class ScriptNarrationTests: XCTestCase {
    private let script = SceneScript(
        scene: "a", name: "A", start_url: URL(string: "https://example.com/")!, intro: "Hello.",
        outro: "Bye.",
        steps: [.init(action: "wait", seconds: 1), .init(action: "wait", seconds: 1, say: "Agents."),
                .init(action: "wait", seconds: 1, say: "Leads.")])

    private func lines(_ texts: [String]) -> [NarrationLine] {
        texts.enumerated().map { NarrationLine(at: Double($0.offset), text: $0.element, duration: 0.5) }
    }

    func testRewrittenAndRemovedSpeechReachesTheScript() {
        var spoken = lines(["Hello.", "Agents.", "Leads.", "Bye."])
        let slots = script.slots(of: spoken)
        spoken[1].text = "Your agents."
        spoken.remove(at: 2)

        let updated = script.updating(slots, from: spoken)

        XCTAssertEqual(updated.narration, ["Hello.", "Your agents.", "Bye."])
        XCTAssertNil(updated.steps[2].say)
    }

    func testUndoingPutsTheWordsBack() {
        let spoken = lines(["Hello.", "Agents.", "Leads.", "Bye."])
        let slots = script.slots(of: spoken)
        let edited = script.updating(slots, from: Array(spoken.dropLast()))

        XCTAssertEqual(edited.updating(slots, from: spoken), script)
    }

    func testALineAddedLaterBelongsToNoStep() {
        let spoken = lines(["Hello.", "Agents.", "Leads.", "Bye."])
        let added = spoken + [NarrationLine(at: 9, text: "Extra.", duration: 1)]

        XCTAssertEqual(script.updating(script.slots(of: spoken), from: added), script)
    }
}

final class QuestionSetTests: XCTestCase {
    private let asked: JSONValue = [
        "intro": "Two things first.",
        "questions": [
            ["id": "who", "question": "Who is it for?",
             "options": [["label": "Developers", "recommended": true], ["label": "Buyers"]]],
            ["id": "data", "question": "Which data?", "multiple": true,
             "options": [["label": "Public", "detail": "On the website"], ["label": "Private"]]],
        ],
    ]

    func testTellsTheAgentWhatWasChosenAndWhatWasTyped() throws {
        var set = try QuestionSet.parse(asked)
        set.answers = ["who": .init(picked: ["Developers"]), "data": .init(picked: ["Public", "Private"], other: "Per customer")]

        XCTAssertEqual(set.reply, """
        My answers:
        1. Who is it for?
           Developers
        2. Which data?
           Public; Private; In my words: Per customer
        """)
        set.answers = ["who": .init(other: "My team")]
        XCTAssertTrue(set.reply.contains("In my words: My team"))
        XCTAssertTrue(set.reply.contains("No preference; you decide."))
        set.answers = [:]
        XCTAssertTrue(set.reply.hasPrefix("I'd rather not answer"))
    }

    func testRefusesQuestionsThatOfferNoChoice() {
        for bad: JSONValue in [
            ["questions": []],
            ["questions": [["id": "a", "question": "Sure?", "options": [["label": "Yes"]]]]],
            ["questions": [["id": "a", "question": "Which?"]]],
        ] {
            XCTAssertThrowsError(try QuestionSet.parse(bad))
        }
    }
}

final class PronunciationTests: XCTestCase {
    private let speech = Pronunciations()

    func testKnownAbbreviationsAreRespelledAndOthersSpelledOut() {
        XCTAssertEqual(speech.speakable("The API and APIs use JSON over MCP."),
                       "The ay pee eye and ay pee eye's use jay son over em see pee.")
        XCTAssertEqual(speech.speakable("Our SDKs run on AWS."), "Our ess dee kay's run on ay double you ess.")
        XCTAssertEqual(speech.speakable("A REST call, then rest."), "A rest call, then rest.")
    }

    func testOnlyWholeWordsChangeAndEmphasisIsNotSpelled() {
        XCTAssertEqual(speech.speakable("This is NOT rapid, and RAPIDAPI1 stays."),
                       "This is NOT rapid, and RAPIDAPI1 stays.")
        // "live" is two words; only the listed phrase is changed.
        XCTAssertEqual(speech.speakable("Live records arrive; agents live here."), "lyve records arrive; agents live here.")
    }

    func testThePersonsOwnWordsWinAndAreKept() throws {
        let store = PronunciationStore(file: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-say-\(UUID().uuidString)/pronunciations.json"))
        defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }

        try store.set("API", spoken: "A pee eye")
        try store.set("nginx", spoken: "engine x")

        XCTAssertEqual(store.load().speakable("The API behind NGINX and nginx."),
                       "The A pee eye behind engine x and engine x.")
        try store.set("API", spoken: "")
        XCTAssertEqual(store.load().speakable("API"), "ay pee eye", "back to the general rule")
    }

    func testALineIsSpokenRespelledButKeptAsWritten() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("aura-spoken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let voice = Recorder()

        let track = try await NarrationRenderer.render(
            [NarrationItem(slot: .intro, text: "The API.")],
            voice: VoiceSample(audioURL: cache, text: ""), voiceID: "v", using: voice, cacheDirectory: cache,
            pronunciations: Pronunciations())

        XCTAssertEqual(voice.sentences, ["The ay pee eye."])
        XCTAssertEqual(track.clips[.intro]?.text, "The API.")
    }

    private final class Recorder: SpeechSynthesizing, @unchecked Sendable {
        private(set) var sentences: [String] = []
        func synthesize(sentence: String, voice: VoiceSample) async throws -> [Float] {
            sentences.append(sentence)
            return [Float](repeating: 0.1, count: Int(SpeechAudio.sampleRate / 2))
        }
    }
}

@MainActor
final class BrowserExplorerTests: XCTestCase {
    private final class Browser: BrowserExploring, @unchecked Sendable {
        func startSteering() async throws -> AsyncStream<BrowserFrame> { AsyncStream { $0.finish() } }
        func steer(_ input: BrowserInput) async {}
        func stopSteering() async throws {}
        let events = AsyncStream<BrowserEvent> { $0.finish() }
        private(set) var launches: [BrowserLaunch] = []
        private(set) var visited: [URL] = []
        private var page = "https://example.com/"

        func launch(_ configuration: BrowserLaunch) async throws -> BrowserSession {
            launches.append(configuration)
            return BrowserSession(chromeProcessID: 1)
        }
        func perform(_ action: DemoAction, pacing: ActionPacing) async throws -> ActionOutcome {
            if case .goto(let url) = action { visited.append(url); page = url.absoluteString }
            return ActionOutcome()
        }
        func inspect() async throws -> PageInspection {
            PageInspection(url: page, title: "", headings: [], text: "", elements: [], signInForm: false,
                           scrollY: 0, maxScrollY: 0)
        }
        func check(_ expectation: Expectation, timeout: TimeInterval) async throws -> Bool { true }
        func startFrames(into directory: URL) async throws {}
        func play() async throws {}
        func stage(shown: [String], drawn: [String]) async throws {}
        func drawing() async throws -> PageDrawing { PageDrawing(ids: [], problems: []) }
        func address() async throws -> URL { URL(string: page)! }
        func screenshot() async throws -> Data { Data() }
        func signInHost() async throws -> String { "example.com" }
        func signIn(_ credential: Credential, host: String) async throws {}
        func clearSession() async throws {}
        func close() async {}
    }

    private let folder = FileManager.default.temporaryDirectory

    func testIsHiddenUnlessThePersonAsksToSeeItAndMovesWhenTheyChangeTheirMind() async throws {
        let browser = Browser()
        var shows = false
        let explorer = BrowserExplorer(profile: self.folder, pages: self.folder, preview: folder.appendingPathComponent("p.jpg"),
                                       showsWindow: { shows }) { browser }

        _ = try await explorer.open(URL(string: "https://example.com/a")!)
        XCTAssertEqual(browser.launches.map(\.scale), [1], "hidden")
        XCTAssertNotNil(browser.launches[0].preview)

        shows = true
        try await explorer.apply()
        XCTAssertEqual(browser.launches.map(\.scale), [1, nil], "on screen")
        XCTAssertEqual(browser.visited.last?.absoluteString, "https://example.com/a", "where it was")

        try await explorer.apply()
        XCTAssertEqual(browser.launches.count, 2, "nothing changed")
        await explorer.close()
    }

    func testHandingOverKeepsThePageAndAHandOverLeftOpenIsClosed() async throws {
        let browser = Browser()
        let explorer = BrowserExplorer(profile: self.folder, pages: self.folder, showsWindow: { false }) { browser }
        _ = try await explorer.open(URL(string: "https://example.com/code")!)

        let screen = try await explorer.handOver()
        XCTAssertNotNil(screen)
        XCTAssertEqual(browser.launches.map(\.scale), [1], "nothing opens on screen")

        await explorer.endHandOver()
        _ = try await explorer.open(URL(string: "https://example.com/")!)
        XCTAssertEqual(browser.launches.count, 2, "the one they had was closed")
        await explorer.close()
    }
}

final class PageStoreTests: XCTestCase {
    func testPagesAreWrittenByNameNeverByPath() throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-pages-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.root) }
        let project = try store.create(title: "Deck").id

        try store.writePage("title.html", content: "<h1>Hi</h1>", in: project)

        XCTAssertEqual(try store.page("title.html", in: project), "<h1>Hi</h1>")
        XCTAssertEqual(store.pages(project).map(\.lastPathComponent), ["title.html"])
        for name in ["../project.json", "a/b.html", ".hidden.html", "run.sh", "", "title"] {
            XCTAssertThrowsError(try store.writePage(name, content: "x", in: project), name)
        }
    }

    func testADrawingSceneReadsAsWhatIsDrawnAndSaid() throws {
        let script = try SceneScript.parse([
            "scene": "flow", "name": "Flow", "start_url": "https://pages.aura.invalid/a.html", "shown": ["user"],
            "steps": [["action": "draw", "ids": ["api", "user->api"], "say": "The API.", "zoom": true],
                      ["action": "trace", "ids": ["user->api"]]],
        ])
        let spec = try script.spec(id: UUID(), origins: [])

        XCTAssertEqual(spec.shown, ["user"])
        XCTAssertEqual(spec.steps.map(\.action), [.draw(ids: ["api", "user->api"]), .trace(ids: ["user->api"])])
        XCTAssertEqual(spec.steps[0].zoom, .target)
        XCTAssertTrue(script.markdown(number: 1).contains("1. Draw api, user->api (zoom in)"))
        XCTAssertEqual(try JSONDecoder().decode(DemoSpec.self, from: JSONEncoder().encode(spec)), spec)
    }

    func testADrawingPageCarriesItsDefinitionAsDataOnly() throws {
        let page = try Pages.page(.board, definition: ["title": "</script><script>bad()</script>"])

        XCTAssertFalse(page.contains("<script>bad"))
        XCTAssertTrue(page.contains("\\u003c"))
    }

    func testEverySceneMayShowTheProjectsOwnPages() throws {
        let script = SceneScript(scene: "a", name: "A", start_url: URL(string: "https://example.com/")!,
                                 steps: [.init(action: "wait", seconds: 1)])

        XCTAssertEqual(try script.spec(id: UUID(), origins: []).allowedOrigins, ["https://example.com", Pages.origin])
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

final class MarkdownBlockTests: XCTestCase {
    func testSplitsAMessageIntoBlocksThatCanBeLaidOut() {
        let blocks = MarkdownBlock.parse("""
        ## Scenes

        I made **two**:

        1. Opening
        2. Agents
           - with a zoom

        | Scene | Length |
        | --- | --- |
        | Opening | 8s |

        ```
        export
        ```

        > Ask for changes.
        """)

        XCTAssertEqual(blocks.map(\.kind), [
            .heading(level: 2), .paragraph,
            .listItem(marker: "1.", depth: 0), .listItem(marker: "2.", depth: 0), .listItem(marker: "•", depth: 1),
            .table(rows: [[AttributedString("Scene"), AttributedString("Length")],
                          [AttributedString("Opening"), AttributedString("8s")]]),
            .code, .quote,
        ])
        XCTAssertEqual(String(blocks[1].text.characters), "I made two:")
        XCTAssertEqual(String(blocks[6].text.characters), "export")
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
        private(set) var prompts: [String] = []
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
            lock.withLock { prompts.append(prompt.text) }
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
                    continuation.yield(.thought("Check "))
                    continuation.yield(.thought("the page."))
                    continuation.yield(.text("Done."))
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
            project: project, store: store, takes: TakeLibrary(speech: SpeechEngineHub(), directory: store.root), backend: { agent },
            makeToolbox: { current, timeline in
                StudioToolbox(
                    project: current, store: store,
                    // Recording stops at the voice, before any real browser could open.
                    producer: VideoProducer(
                        engine: BrowserEngineInstaller(), recorder: RecordingController(), vault: FakeVault(),
                        voice: { throw NoVoice() }),
                    vault: FakeVault(),
                    explorer: BrowserExplorer(profile: store.browserProfile(project.id), pages: store.pagesFolder(project.id)) {
                        throw BrowserHostError.unavailable
                    },
                    timeline: timeline,
                    animator: AnimationProducer(
                        browser: { throw BrowserHostError.unavailable },
                        library: AssetLibrary(folder: store.root.appendingPathComponent("Library")), recordings: store.root)
                )
            },
            changed: { _ in }
        )
    }

    func testAnAgentSeesFewToolsAndReachesTheRestThroughTheCatalogue() async throws {
        let session = try session(FakeAgent())
        XCTAssertEqual(session.toolbox.tools.map(\.name), ["ask_user", "list_scenes", "find_tools", "use_tool", "job_status"])

        let find = try XCTUnwrap(session.toolbox.tool(named: "find_tools"))
        let found = try await find.call(["groups": ["audio"]])
        guard case .text(let described)? = found.content.first else { return XCTFail("no text") }
        XCTAssertTrue(described.contains("compose_music"), described)
        XCTAssertFalse(described.contains("browser_open"), "only what was asked for")

        let use = try XCTUnwrap(session.toolbox.tool(named: "use_tool"))
        let listed = try await use.call(["name": "list_sounds", "arguments": "{}"])
        XCTAssertFalse(listed.isError)
        let refused = try await use.call(["name": "list_sounds", "arguments": ["loud": true]])
        XCTAssertTrue(refused.isError)
        let unknown = try await use.call(["name": "rm"])
        XCTAssertTrue(unknown.isError)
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
            .thought("Check the page."),
            .agent("Done."),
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

    func testQuestionsWaitInTheConversationAndTheirAnswersGoBackToTheAgent() async throws {
        let agent = FakeAgent()
        let session = try session(agent)
        let ask = try XCTUnwrap(session.toolbox.tool(named: "ask_user"))
        _ = try await ask.run(["questions": [["id": "who", "question": "Who is it for?",
                                              "options": [["label": "Developers"], ["label": "Buyers"]]]]])
        let card = try XCTUnwrap(session.items.last)

        session.answerQuestions(card.id, ["who": .init(picked: ["Buyers"])])
        for _ in 0..<200 where session.isWorking { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(agent.prompts, ["My answers:\n1. Who is it for?\n   Buyers"])
        guard case .questions(let asked) = session.items.first?.content else { return XCTFail("no card") }
        XCTAssertTrue(asked.isClosed)
        XCTAssertEqual(asked.answers["who"]?.picked, ["Buyers"])
        XCTAssertFalse(session.items.contains { if case .user = $0.content { true } else { false } })
        session.answerQuestions(card.id, [:])
        XCTAssertEqual(agent.prompts.count, 1, "answered once")
        XCTAssertEqual(store.messages(session.project.id), session.items)
        await session.close()
    }

    func testTheFirstRecordingIsHeldOnceUntilTheAgentHasAsked() async throws {
        let session = try session(FakeAgent())
        let record = try XCTUnwrap(session.toolbox.tool(named: "record_scene"))
        let scene: JSONValue = ["scene": [
            "scene": "a", "name": "A", "start_url": "https://example.com/",
            "steps": [["action": "wait", "seconds": 1, "say": "Hi."]],
        ]]

        let first = try await record.run(scene)
        XCTAssertTrue(first.isError)
        XCTAssertTrue(session.scenes.isEmpty)
        let second = try await record.run(scene)
        XCTAssertFalse(second.isError, "for when they said not to ask")
        for _ in 0..<200 where session.toolbox.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        await session.close()
    }

    func testFilesGoWithTheMessageAndTheAgentIsToldToReadThem() async throws {
        let agent = FakeAgent()
        let session = try session(agent)
        let notes = store.root.appendingPathComponent("brief.txt")
        try Data("The records are private.".utf8).write(to: notes)

        session.attach([notes])
        XCTAssertEqual(session.attaching, ["brief.txt"])
        session.send("Explain it")
        for _ in 0..<200 where session.isWorking { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(agent.prompts, [
            "Explain it\n\n[Aura: the person attached “brief.txt” at attachments/brief.txt. Read them before you ask or plan.]"
        ])
        XCTAssertEqual(session.items.prefix(2).map(\.content), [.attached(["brief.txt"]), .user("Explain it")])
        XCTAssertTrue(session.attaching.isEmpty)
        let workspace = try XCTUnwrap(agent.opened.first?.workspace)
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("attachments/brief.txt"), encoding: .utf8),
                       "The records are private.")
        await session.close()
    }

    /// A scene with a real two second take, so there is a video on screen.
    private func addRecordedScene(to session: ProjectSession, handEdited: Bool = false) async throws {
        let folder = SessionFolder.make(date: Date(), suffix: "take", baseDirectory: store.root)
        try FileManager.default.createDirectory(at: folder.rootURL, withIntermediateDirectories: true)
        try Data(#"{"ts":0,"type":"record_start"}"#.utf8).write(to: folder.eventsURL)
        try await TestMedia.writeVideo(to: folder.screenURL, seconds: 2)
        var scene = VideoScene(id: "agents", name: "Agents", order: 1)
        scene.add(SceneTake(session: folder.id, handEdited: handEdited, duration: 2))
        try store.save(scene, in: session.project.id)
        session.refreshScenes()
        await session.syncTimeline()
    }

    func testTheAgentIsToldWhereThePersonIsOnTheVideo() async throws {
        let agent = FakeAgent()
        let session = try session(agent)
        try await addRecordedScene(to: session)
        let review = try XCTUnwrap(session.review)
        await review.load()
        review.selection = StampSpan(start: 0.5, end: 1)

        session.send("Cut this")
        for _ in 0..<500 where session.isWorking { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(agent.prompts, [
            "Cut this\n\n[Aura: their playhead is at 0.0 s in scene “Agents” (id agents); they have selected 0.5 to 1.0 s.]"
        ])
        XCTAssertEqual(session.items.first?.content, .user("Cut this"), "the note is not shown")
        await session.close()
    }

    func testRecordingOverASceneTheyEditedNeedsTheirAgreement() async throws {
        let session = try session(FakeAgent())
        try await addRecordedScene(to: session, handEdited: true)
        let record = try XCTUnwrap(session.toolbox.tool(named: "record_scene"))
        session.toolbox.hasAsked = { true }
        var arguments: [String: JSONValue] = ["scene": [
            "scene": "agents", "name": "Agents", "start_url": "https://example.com/",
            "steps": [["action": "wait", "seconds": 1, "say": "Hello."]],
        ]]

        let refused = try await record.run(.object(arguments))
        XCTAssertTrue(refused.isError)
        XCTAssertFalse(session.toolbox.isBusy, "nothing was recorded")

        arguments["replace_hand_edits"] = true
        let agreed = try await record.run(.object(arguments))
        XCTAssertFalse(agreed.isError)
        for _ in 0..<500 where session.toolbox.isBusy { try await Task.sleep(for: .milliseconds(10)) }
        await session.close()
    }

    func testARecordingThatFailsStillLeavesTheScenesScriptToFix() async throws {
        let session = try session(FakeAgent())
        let tool = try XCTUnwrap(session.toolbox.tool(named: "record_scene"))
        session.toolbox.hasAsked = { true }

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
