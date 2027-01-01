import AgentKit
import AVFoundation
import Foundation

/// The tools one project's agent works with: explore the site, record a video scene by scene, and
/// edit it. Nothing here hands the agent a credential.
@MainActor
final class StudioToolbox: ObservableObject {
    /// Something waiting on the person, shown in the conversation.
    @Published var request: PersonRequest?
    @Published private(set) var activity: String?
    /// A scene was recorded, edited, moved or removed, or a page written. The id is the scene to show.
    var onScenesChanged: (String?) -> Void = { _ in }
    var onExport: (URL) -> Void = { _ in }
    var onLibraryChanged: () -> Void = {}
    /// The agent's browser was signed into a site, with the person's saved sign-in.
    var onSignedIn: (String) -> Void = { _ in }
    /// Puts questions to the person, in the conversation.
    var onQuestions: (QuestionSet) -> Void = { _ in }
    var hasAsked: () -> Bool = { false }
    /// Reminded once to ask before the first recording.
    private var remindedToAsk = false
    var onProjectChange: ((inout StudioProject) -> Void) -> Void = { _ in }

    let log: ActivityLog

    private let project: () -> StudioProject
    private let store: ProjectStore
    private let producer: VideoProducer
    private let animator: AnimationProducer
    private let vault: any CredentialStoring
    private let explorer: BrowserExplorer
    private let timeline: SharedTimeline
    private var takes: TakeLibrary { timeline.takes }
    private let pronunciations: PronunciationStore
    private let allowedClicks: AllowedClicks
    private let jobs = ToolJobs()

    init(
        project: @escaping () -> StudioProject, store: ProjectStore, producer: VideoProducer,
        vault: any CredentialStoring, explorer: BrowserExplorer, timeline: SharedTimeline,
        animator: AnimationProducer, pronunciations: PronunciationStore = PronunciationStore(),
        allowedClicks: AllowedClicks = AllowedClicks()
    ) {
        self.project = project
        self.store = store
        self.producer = producer
        self.animator = animator
        self.vault = vault
        self.explorer = explorer
        self.timeline = timeline
        self.pronunciations = pronunciations
        self.allowedClicks = allowedClicks
        log = ActivityLog(file: store.folder(project().id).appendingPathComponent("activity.json"))
        explorer.onVisit = { [weak self] origin in
            self?.onProjectChange { project in
                if !project.visitedOrigins.contains(origin) { project.visitedOrigins.append(origin) }
            }
        }
    }

    private var id: UUID { project().id }

    /// Ends everything in progress: the browser, a take, waiting prompts.
    func shutdown() async {
        jobs.cancelAll()
        abandon?()
        request = nil
        await explorer.close()
    }

    /// What an agent always sees: asking, waiting, the scene list and the way to everything else.
    var tools: [AuraTool] { [askUser, sceneList] + catalogue.tools + [jobStatus] }

    var catalogue: ToolCatalogue {
        let animation = AnimationTools(toolbox: self, producer: animator)
        return ToolCatalogue(groups: [
            ToolGroup(name: "animation", summary: "Film anime or cartoon scenes: characters, crowds, fights, camera.",
                      tools: animation.filming),
            ToolGroup(name: "library", summary: "Characters, models, sprites, sets, moves to reuse and design.",
                      tools: animation.librarian),
            ToolGroup(name: "audio", summary: "Sound effects, composing music, how words are said.",
                      tools: [soundList] + MusicTools(sounds: takes.sounds).tools + voiceTools),
            ToolGroup(name: "editing", summary: "Read and edit the timeline; export the finished video.", tools: editingTools),
            ToolGroup(name: "scenes", summary: "Film website scenes; read scripts; reorder and delete scenes.", tools: sceneTools),
            ToolGroup(name: "web", summary: "Explore websites in Aura's browser, sign in.", tools: browserTools),
            ToolGroup(name: "pages", summary: "Slides, diagrams and pages of your own; their attached files.",
                      tools: pageTools + attachmentTools),
        ])
    }

    var projectTitle: String { project().title }

    /// Something was added to the library.
    func libraryChanged() { onLibraryChanged() }

    /// Any tool by name, listed or in the catalogue.
    func tool(named name: String) -> AuraTool? {
        tools.first { $0.name == name } ?? catalogue.tool(named: name)
    }
    var isBusy: Bool { jobs.isBusy }
    var runningJobs: [String] { jobs.running }

    /// Waits for these jobs and says how each ended, for an agent that stopped waiting.
    func outcomes(of ids: [String]) async -> String {
        var lines: [String] = []
        for id in ids {
            guard let job = await jobs.outcome(id) else { continue }
            lines.append("\(id) \(job.status.rawValue): \(job.result ?? job.progress)")
        }
        return lines.joined(separator: "\n")
    }

    /// The agent has finished answering.
    func turnEnded() async {
        // What the person took for themselves is theirs until they give it back.
        guard !jobs.isBusy, request == nil else { return }
        await explorer.endHandOver()
    }

    /// Logs a call for the action panel, and returns what to do with its result. Waiting on a job
    /// is not logged: the job's own entry shows its progress.
    func observe(_ tool: String, _ arguments: JSONValue) -> (ToolResult) -> Void {
        // What is logged is the tool that was used, not the way to it.
        if tool == "use_tool" {
            return observe(arguments["name"]?.string ?? "", ToolCatalogue.arguments(of: arguments))
        }
        guard tool != "job_status", tool != "find_tools" else { return { _ in } }
        let title = Self.titles[tool] ?? tool
        let detail = Self.summary(arguments)
        let entry = Self.jobTools.contains(tool) ? nil : log.start(title, detail: detail)
        return { [log] result in
            // A tool that starts a job is shown by the job's own line, unless it was refused.
            guard entry != nil || result.isError else { return }
            let text = result.content.lazy.compactMap { if case .text(let text) = $0 { text } else { nil } }.first ?? ""
            log.finish(entry ?? log.start(title, detail: detail), failed: result.isError, result: text)
        }
    }

    private static let jobTools: Set<String> = [
        "browser_sign_in", "browser_enter_code", "browser_hand_over", "record_scene", "record_animation", "video_edit", "export_video",
    ]
    private static let titles = [
        "browser_open": "Open page", "browser_look": "Look at the page", "browser_click": "Click",
        "browser_type": "Type", "browser_press": "Press key", "browser_scroll": "Scroll",
        "browser_sign_in": "Sign in", "browser_enter_code": "Enter a code", "browser_hand_over": "Hand you the browser", "browser_sign_out": "Sign out", "list_scenes": "Read the scene list",
        "record_scene": "Record scene", "get_script": "Read a script", "reorder_scenes": "Reorder scenes",
        "delete_scene": "Delete a scene", "video_timeline": "Read the timeline", "video_edit": "Edit video",
        "export_video": "Export video", "write_page": "Write a page", "read_page": "Read a page",
        "draw_diagram": "Draw a diagram", "draw_board": "Draw a whiteboard",
        "set_pronunciation": "Set a pronunciation", "list_pronunciations": "Read pronunciations",
        "ask_user": "Ask you", "show_attachment": "Put your file in a slide", "list_sounds": "Read the sound library",
        "stage_guide": "Read the animation guide", "list_library": "Read the character library", "get_asset": "Read an asset",
        "save_asset": "Save to the library", "preview_animation": "Preview the animation", "record_animation": "Film scene",
        "compose_music": "Compose music",
    ]

    /// What the call was about, in a few words.
    private static func summary(_ arguments: JSONValue) -> String {
        if let target = arguments["target"] {
            return ["name", "text", "testId", "css", "role"].lazy.compactMap { target[$0]?.string }.first ?? ""
        }
        if let scene = arguments["scene"]?["name"]?.string ?? arguments["scene"]?["scene"]?.string { return scene }
        if let first = arguments["questions"]?.array?.first?["question"]?.string { return first }
        return ["name", "written", "url", "scene", "text", "key"].lazy.compactMap { arguments[$0]?.string }.first ?? ""
    }

    // MARK: - Browser

    private var browserTools: [AuraTool] {
        let target: JSONValue = [
            "type": "object",
            "description": "Copy an element's target from browser_look: {testId} or {role, name} or {text} or {css}.",
            "properties": [
                "testId": ["type": "string"], "role": ["type": "string"], "name": ["type": "string"],
                "text": ["type": "string"], "css": ["type": "string"],
            ],
        ]
        return [
            AuraTool("browser_open", "Open a web page in Aura's browser and describe it.",
                     properties: ["url": ["type": "string"]], required: ["url"]) { [unowned self] arguments in
                guard let url = arguments["url"]?.string.flatMap(URL.init(string:)) else {
                    return .failure("url must be a full https address.")
                }
                activity = "Exploring \(url.host() ?? url.absoluteString)"
                return .json(try await explorer.open(url))
            },
            AuraTool("browser_look", "Describe the current page: elements with targets, headings and text. "
                     + "Set screenshot to also see it.", properties: ["screenshot": ["type": "boolean"]]) { [unowned self] arguments in
                var result = ToolResult.json(try await explorer.look())
                if arguments["screenshot"]?.bool == true {
                    result.content.append(.image(try await explorer.screenshot(), mimeType: "image/jpeg"))
                }
                return result
            },
            AuraTool("browser_click", "Click an element, then describe the page.",
                     properties: ["target": target], required: ["target"]) { [unowned self] arguments in
                try await click(try element(arguments))
            },
            AuraTool("browser_type", "Type into a field (never passwords; use browser_sign_in).",
                     properties: ["target": target, "text": ["type": "string"]], required: ["target", "text"]) { [unowned self] arguments in
                guard let text = arguments["text"]?.string else { return .failure("text is required.") }
                return .json(try await explorer.perform(.fill(try element(arguments), value: .literal(text))))
            },
            AuraTool("browser_press", "Press Enter, Escape or Tab.",
                     properties: ["key": ["type": "string"]], required: ["key"]) { [unowned self] arguments in
                .json(try await explorer.perform(.press(key: arguments["key"]?.string ?? "")))
            },
            AuraTool("browser_scroll", "Scroll the page to a height in pixels (0 to maxScrollY).",
                     properties: ["y": ["type": "number"]], required: ["y"]) { [unowned self] arguments in
                let y = arguments["y"]?.number ?? 0
                return .json(try await explorer.perform(.scroll(to: ScrollPosition(x: 0, y: y))))
            },
            AuraTool("browser_sign_in", "Sign in on the login form now showing, with the person's saved sign-in "
                     + "(Aura asks them if there is none). Returns a job.") { [unowned self] _ in
                .json(signIn())
            },
            AuraTool("browser_enter_code", "When the page asks for a one-time code (sent by text or email, or from "
                     + "an authenticator), Aura asks the person for it and types it in. Returns a job.") { [unowned self] _ in
                try refuseIfBusy()
                return .json(enterCode())
            },
            AuraTool("browser_hand_over", "Give the person the browser to do what only they can, such as entering "
                     + "a one-time code or solving a CAPTCHA. You cannot use it until they hand it back. Returns a job.",
                     properties: ["reason": ["type": "string", "description": "What they need to do, in one sentence."]],
                     required: ["reason"]) { [unowned self] arguments in
                try refuseIfBusy()
                return .json(handOver(arguments["reason"]?.string ?? "Finish this step in the browser."))
            },
            AuraTool("browser_sign_out", "Forget the open site's cookies and storage, so the signed-out path "
                     + "can be explored.") { [unowned self] _ in
                try await explorer.signOut()
                return .text("Signed out. Open the site again.")
            },
        ]
    }

    private func element(_ arguments: JSONValue) throws -> ElementTarget {
        guard let target = arguments["target"],
              let candidate = try? JSONDecoder().decode(LocatorCandidate.self, from: JSONEncoder().encode(target))
        else { throw StoryboardError.invalid("target must be one of {testId}, {role, name}, {text} or {css}.") }
        return ElementTarget(candidates: [candidate])
    }

    private func signIn() -> ToolJobs.Snapshot {
        job("Signing in") { [self] progress in
            let form = try await explorer.signInForm()
            let host = form.host
            var credential = form.needsSomethingNew ? nil : try vault.credential(for: host)
            var isNew = false
            if credential == nil {
                progress(.waiting_for_person, "Waiting for you to sign in to \(host)")
                switch await ask(abandonedAs: .cancelled, { .signIn(form, answer: $0) }) {
                case .filled(let given): (credential, isNew) = (given, true)
                case .byHand: return try await byHand("Sign in to \(host), then hand the browser back.", progress)
                case .cancelled: throw ProductionError.stopped
                }
            }
            guard let credential else { throw ProductionError.stopped }
            progress(.running, "Signing in on \(host)")
            let signedIn = try await explorer.signIn(credential, host: host)
            // A page asking for a code has taken the password; the code is still to come.
            if let code = try await explorer.codeForm() {
                if isNew { try vault.save(credential, for: host) }
                let after = try await giveCode(code, progress)
                onSignedIn(host)
                return after
            }
            guard signedIn else {
                if !isNew { try vault.forget(host: host) }
                // Once only: trying again by itself could lock the account.
                return try await byHand(
                    "The sign-in to \(host) did not go through. Sign in yourself, then hand the browser back.", progress)
            }
            if isNew { try vault.save(credential, for: host) }
            onSignedIn(host)
            return "Signed in on \(host)."
        }
    }

    private func enterCode() -> ToolJobs.Snapshot {
        job("Entering a code") { [self] progress in
            guard let form = try await explorer.codeForm() else {
                throw StoryboardError.invalid("This page is not asking for a code. Look at it again.")
            }
            return try await giveCode(form, progress)
        }
    }

    /// Asks the person for the code and types it. It goes to the page and nowhere else.
    private func giveCode(
        _ form: CodeForm, _ progress: @escaping (ToolJobs.Status, String) -> Void
    ) async throws -> String {
        progress(.waiting_for_person, "Waiting for the code for \(form.host)")
        switch await ask(abandonedAs: CodeAnswer.cancelled, { .code(form, answer: $0) }) {
        case .entered(let code):
            progress(.running, "Entering the code")
            try await explorer.enterCode(code, host: form.host)
            if try await explorer.codeForm() != nil {
                return "The code was entered and the page still asks for one. Look at it before trying again."
            }
            return "The code was entered on \(form.host). Look at the page."
        case .byHand:
            return try await byHand("Enter the code on \(form.host), then hand the browser back.", progress)
        case .cancelled:
            throw ProductionError.stopped
        }
    }

    private func handOver(_ reason: String) -> ToolJobs.Snapshot {
        job("Handing you the browser") { [self] progress in try await byHand(reason, progress) }
    }

    /// Gives the person the browser and waits until they give it back.
    private func byHand(
        _ reason: String, _ progress: @escaping (ToolJobs.Status, String) -> Void
    ) async throws -> String {
        let screen = try await explorer.handOver()
        progress(.waiting_for_person, reason)
        await waitForHandBack(of: screen, reason)
        if Task.isCancelled {
            await explorer.endHandOver()
            throw CancellationError()
        }
        progress(.running, "Taking the browser back")
        let page = try await explorer.handBack()
        let state = page.signInForm ? "A sign-in form is still showing." : "No sign-in form is showing."
        return "They handed the browser back. It is at \(page.url) (“\(page.title)”). \(state) Look before going on."
    }

    private func waitForHandBack(of screen: BrowserScreen, _ reason: String) async {
        let windowName = explorer.windowName
        await ask(abandonedAs: ()) { answer in
            .takeOver(HandOver(
                reason: reason, screen: screen, windowName: windowName,
                showWindow: { [weak self] in self?.explorer.showWindow() }, resume: { answer(()) }))
        }
    }

    /// The person takes the browser without being asked, and gives it back when they like.
    func takeOver() async {
        guard request == nil, !jobs.isBusy else { return }
        do {
            let screen = try await explorer.handOver()
            await waitForHandBack(of: screen, "You have the browser.")
            _ = try await explorer.handBack()
        } catch {
            await explorer.endHandOver()
        }
    }

    /// Puts something to the person in the conversation and waits. `shutdown` gives up on it, so a
    /// stopped job never hangs.
    private func ask<Answer: Sendable>(
        abandonedAs fallback: Answer, _ make: (@escaping (Answer) -> Void) -> PersonRequest
    ) async -> Answer {
        await withCheckedContinuation { continuation in
            var answered = false
            let answer: (Answer) -> Void = { [weak self] value in
                guard !answered else { return }
                answered = true
                self?.abandon = nil
                self?.request = nil
                continuation.resume(returning: value)
            }
            abandon = { answer(fallback) }
            request = make(answer)
        }
    }

    private var abandon: (() -> Void)?

    /// Asks about the clicks the person has not already said always to allow.
    private func mayClick(_ labels: [String], on site: String) async -> Bool {
        let unasked = labels.filter { !allowedClicks.contains($0, on: site) }
        if unasked.isEmpty { return true }
        let action = unasked.joined(separator: "”, “")
        let answer = await ask(abandonedAs: ClickAnswer.refused) { .approve(action: action, site: site, answer: $0) }
        if answer == .always { unasked.forEach { allowedClicks.allow($0, on: site) } }
        return answer != .refused
    }

    /// A click, first asked about when it spends or destroys and has not been allowed for good.
    private func click(_ target: ElementTarget) async throws -> ToolResult {
        let site = explorer.currentHost
        guard let label = explorer.riskyLabel(of: target), !allowedClicks.contains(label, on: site) else {
            return .json(try await explorer.perform(.click(target)))
        }
        try refuseIfBusy()
        return .json(job("Asking before “\(label)”") { [self] progress in
            progress(.waiting_for_person, "Waiting for you to allow “\(label)”")
            guard await mayClick([label], on: site) else {
                throw StoryboardError.invalid("They did not allow clicking “\(label)”. Do not try to do it another way.")
            }
            progress(.running, "Clicking “\(label)”")
            let page = try await explorer.perform(.click(target))
            return String(decoding: try JSONEncoder().encode(page), as: UTF8.self)
        })
    }

    // MARK: - Pages

    private var pageTools: [AuraTool] {
        drawingTools + [
            AuraTool("write_page", "Write a page of your own, such as a slide or diagram, for Aura's browser to "
                     + "show and film. Writing a name again replaces it. Returns its address.",
                     properties: [
                        "name": ["type": "string", "description": "A file name ending .html, .css, .js, .svg or .json."],
                        "content": ["type": "string"],
                     ], required: ["name", "content"]) { [unowned self] arguments in
                try refuseIfBusy()
                let name = arguments["name"]?.string ?? ""
                guard let content = arguments["content"]?.string else { return .failure("content is required.") }
                try store.writePage(name, content: content, in: id)
                onScenesChanged(nil)
                return .text(Pages.url(name))
            },
            AuraTool("read_page", "A page you wrote. Without a name, the files there are.",
                     properties: ["name": ["type": "string"]]) { [unowned self] arguments in
                if let name = arguments["name"]?.string { return .text(try store.page(name, in: id)) }
                return .json(store.pages(id).map { Pages.url($0.lastPathComponent) })
            },
        ]
    }

    private var drawingTools: [AuraTool] {
        let name: JSONValue = ["type": "string", "description": "A short name for the page, e.g. architecture."]
        let look: [String: JSONValue] = [
            "title": ["type": "string"],
            "style": ["type": "string", "enum": ["sketch", "clean"], "description": "sketch (hand-drawn) is the default."],
            "theme": ["type": "string", "enum": ["dark", "light"]],
        ]
        return [
            AuraTool("draw_diagram", "Make a page from a mermaid flowchart or sequenceDiagram, laid out automatically, "
                     + "whose parts a scene can draw one at a time. Returns its address, the part ids and a picture.",
                     properties: look.merging(["name": name, "mermaid": ["type": "string"]]) { $1 },
                     required: ["name", "mermaid"]) { [unowned self] arguments in
                guard let source = arguments["mermaid"]?.string else { return .failure("mermaid is required.") }
                return try await draw(.diagram, arguments, content: ["source": .string(source)])
            },
            AuraTool("draw_board", "Make a whiteboard page of shapes, arrows and words placed on a 1440×810 board, "
                     + "whose items a scene can draw one at a time. Returns its address, ids, layout problems and a picture.",
                     properties: look.merging(["name": name, "items": Self.boardItems]) { $1 },
                     required: ["name", "items"]) { [unowned self] arguments in
                guard let items = arguments["items"], items.array?.isEmpty == false else { return .failure("items are required.") }
                return try await draw(.board, arguments, content: ["items": items])
            },
        ]
    }

    private static let boardItems: JSONValue = [
        "type": "array",
        "description": "Drawn in this order, later on top. A box that holds others is a container.",
        "items": [
            "type": "object",
            "required": ["id", "kind"],
            "properties": [
                "id": ["type": "string"],
                "kind": ["type": "string", "enum": ["box", "ellipse", "diamond", "cylinder", "text", "arrow", "line"]],
                "x": ["type": "number", "description": "Left of a shape; centre of a text."],
                "y": ["type": "number"], "width": ["type": "number"], "height": ["type": "number"],
                "label": ["type": "string"],
                "from": ["type": "string", "description": "Arrow or line: the id it leaves."],
                "to": ["type": "string"],
                "points": ["type": "array", "description": "[[x, y], …] for a freehand line, or to route an arrow.",
                           "items": ["type": "array", "items": ["type": "number"]]],
                "color": ["type": "string"], "fill": ["type": "string"], "dashed": ["type": "boolean"],
                "size": ["type": "number", "description": "Text size."],
            ],
        ],
    ]

    private struct Drawn: Encodable {
        let url: String
        let ids: [String]
        let problems: [String]
    }

    /// Writes the page, opens it, and reports what it drew.
    private func draw(_ kind: Pages.Drawing, _ arguments: JSONValue, content: [String: JSONValue]) async throws -> ToolResult {
        try refuseIfBusy()
        var definition = content
        for key in ["title", "style", "theme"] { definition[key] = arguments[key] }
        let given = arguments["name"]?.string ?? ""
        let name = given.hasSuffix(".html") ? given : "\(given).html"
        try store.writePage(name, content: try Pages.page(kind, definition: .object(definition)), in: id)
        onScenesChanged(nil)
        guard let url = URL(string: Pages.url(name)) else { return .failure("name must be a plain file name.") }
        activity = "Drawing \(given)"
        _ = try await explorer.open(url)
        let drawing = try await explorer.drawing()
        var result = ToolResult.json(Drawn(url: url.absoluteString, ids: drawing.ids, problems: drawing.problems))
        result.content.append(.image(try await explorer.screenshot(), mimeType: "image/jpeg"))
        return result
    }

    // MARK: - Asking

    private var askUser: AuraTool {
        let option: JSONValue = [
            "type": "object", "required": ["label"],
            "properties": [
                "label": ["type": "string", "description": "A concrete choice, in a few words."],
                "detail": ["type": "string", "description": "What choosing it means for the video."],
                "recommended": ["type": "boolean", "description": "The one you would pick."],
            ],
        ]
        return AuraTool("ask_user", "Ask the person what they mean, as choices you work out for this request. They can "
                        + "always type their own answer. Then end your turn: the answers arrive as the next message.",
                        properties: [
                            "intro": ["type": "string", "description": "One or two sentences: what you found and why you ask."],
                            "questions": [
                                "type": "array",
                                "items": [
                                    "type": "object", "required": ["id", "question", "options"],
                                    "properties": [
                                        "id": ["type": "string"], "question": ["type": "string"],
                                        "why": ["type": "string"],
                                        "multiple": ["type": "boolean", "description": "More than one may apply."],
                                        "options": ["type": "array", "items": option],
                                    ],
                                ],
                            ],
                        ], required: ["questions"]) { [unowned self] arguments in
            onQuestions(try QuestionSet.parse(arguments))
            return .text("The questions are on screen. End your turn now, without calling anything else; their answers "
                         + "arrive as your next message.")
        }
    }

    // MARK: - Attachments

    /// The agent reads attached files itself; only putting one in the video needs Aura.
    private var attachmentTools: [AuraTool] {
        [
            AuraTool("show_attachment", "Make an attached picture or PDF page available to your pages, to show it in "
                     + "the video. Returns its address.",
                     properties: [
                        "name": ["type": "string", "description": "The attached file's name, such as spec.pdf."],
                        "page": ["type": "integer"],
                     ], required: ["name"]) { [unowned self] arguments in
                let page = arguments["page"]?.number.map(Int.init) ?? 1
                let url = try store.showAttachment(arguments["name"]?.string ?? "", page: page, in: id)
                onScenesChanged(nil)
                return .text(url)
            },
        ]
    }

    // MARK: - Voice

    private var voiceTools: [AuraTool] {
        [
            AuraTool("set_pronunciation", "Teach the narrator how to say a word or phrase: give it spelled the way it "
                     + "sounds. Applies to every project; captions keep the written word. An empty spoken removes it.",
                     properties: ["written": ["type": "string"], "spoken": ["type": "string"]],
                     required: ["written", "spoken"]) { [unowned self] arguments in
                guard let written = arguments["written"]?.string, !written.isEmpty,
                      let spoken = arguments["spoken"]?.string else { return .failure("written and spoken are required.") }
                try pronunciations.set(written, spoken: spoken)
                return .text("Saved. Record the scenes that say “\(written)” again to hear it.")
            },
            AuraTool("list_pronunciations", "The words the narrator is told how to say.") { [unowned self] _ in
                .json(pronunciations.load().all)
            },
        ]
    }

    // MARK: - Jobs

    private var jobStatus: AuraTool {
        AuraTool("job_status", "Wait for a job: returns when it ends, or after wait_seconds (at most 40). For a long "
                 + "one you may end your turn instead: Aura tells you when it ends.",
                 properties: ["job_id": ["type": "string"], "wait_seconds": ["type": "number"]], required: ["job_id"]) { [unowned self] arguments in
            let id = arguments["job_id"]?.string ?? ""
            guard let job = await jobs.wait(id, seconds: arguments["wait_seconds"]?.number ?? ToolJobs.longestWait) else {
                return .failure("There is no job \(id).")
            }
            return .json(job)
        }
    }

    /// Starts a job with its own line in the action panel, updated as it goes. Jobs capture the
    /// toolbox strongly, so it outlives a project closed while one is still ending.
    func job(
        _ title: String,
        _ work: @escaping @MainActor (_ progress: @escaping (ToolJobs.Status, String) -> Void) async throws -> String
    ) -> ToolJobs.Snapshot {
        jobs.start { [self] progress in
            let entry = log.start(title)
            activity = title
            defer { activity = nil }
            do {
                let result = try await work { [weak self] status, text in
                    self?.log.update(entry, detail: text)
                    self?.activity = text
                    progress(status, text)
                }
                log.finish(entry, failed: false, result: result)
                return result
            } catch {
                log.finish(entry, failed: true, result: error.localizedDescription)
                throw error
            }
        }
    }

    func refuseIfBusy() throws {
        if explorer.isHandedOver && !jobs.isBusy {
            throw StoryboardError.invalid("They have the browser. Wait until they hand it back.")
        }
        if jobs.isBusy { throw StoryboardError.invalid("Something is still running; wait for it with job_status.") }
    }

    // MARK: - Scenes

    private var sceneList: AuraTool {
        AuraTool("list_scenes", "The project's scenes in order, with length, place on the video and what is said.") { [unowned self] _ in
            try await timeline.sync()
            return .json(store.scenes(id).map(summary))
        }
    }

    private var sceneTools: [AuraTool] {
        let sceneID: JSONValue = ["type": "string", "description": "A scene id from list_scenes."]
        return [
            AuraTool("record_scene", "Rehearse and record one scene from its script, narrated and rendered. A scene "
                     + "with an existing id is re-recorded in its place. Returns a job.",
                     properties: ["scene": Self.sceneSchema,
                                  "position": ["type": "integer", "description": "1-based place for a new scene."],
                                  "replace_hand_edits": ["type": "boolean", "description":
                                    "Set only after they agreed to lose their own edits to this scene."]],
                     required: ["scene"]) { [unowned self] arguments in
                try refuseIfBusy()
                if let reminder = askFirst("record_scene") { return reminder }
                let script = try SceneScript.parse(arguments["scene"] ?? .null)
                if let refusal = try await refuseToReplaceHandEdits(script.scene, arguments) { return refusal }
                return .json(try record(script, at: arguments["position"]?.number.map(Int.init)))
            },
            AuraTool("get_script", "A scene's script.", properties: ["scene": sceneID], required: ["scene"]) { [unowned self] arguments in
                let scene = try find(arguments)
                if let animation = store.animation(of: scene, in: id) { return .json(animation.json) }
                guard let script = store.script(of: scene, in: id) else { return .failure("It has no script.") }
                return .json(script)
            },
            AuraTool("reorder_scenes", "Put the scenes in this order.",
                     properties: ["scenes": ["type": "array", "items": ["type": "string"]]], required: ["scenes"]) { [unowned self] arguments in
                try refuseIfBusy()
                try store.reorder((arguments["scenes"]?.array ?? []).compactMap(\.string), in: id)
                onScenesChanged(nil)
                return .text("Reordered.")
            },
            AuraTool("delete_scene", "Remove a scene and its videos.", properties: ["scene": sceneID], required: ["scene"]) { [unowned self] arguments in
                try refuseIfBusy()
                try store.delete(try find(arguments), in: id)
                onScenesChanged(nil)
                return .text("Deleted.")
            },
        ]
    }

    private var soundList: AuraTool {
        AuraTool("list_sounds", "The sounds and music that can be put on the video: Aura's, and files in the library.") { [unowned self] _ in
            .json(takes.sounds.sounds.map { SoundSummary(name: $0.name, theirs: $0.file != nil) })
        }
    }

    private var editingTools: [AuraTool] {
        [
            AuraTool("look_at_video", "Still pictures from the filmed video at these moments, to check your work.",
                     properties: ["times": ["type": "array", "items": ["type": "number"], "description": "Seconds on the whole video; up to 12."]],
                     required: ["times"]) { [unowned self] arguments in
                try await timeline.sync()
                let scenes = store.scenes(id)
                let moments = (arguments["times"]?.array ?? []).compactMap(\.number).prefix(12).compactMap { time -> ContactSheet.Moment? in
                    guard let place = timeline.places.last(where: { $0.span.start <= time }),
                          let scene = scenes.first(where: { $0.id == place.scene }), let take = scene.take,
                          let video = store.video(of: take, scene: scene, in: id) else { return nil }
                    let inScene = min(max(0, time - place.span.start), max(0, take.duration - 0.1))
                    return ContactSheet.Moment(video: video, time: inScene, label: String(format: "%.1f s %@", time, scene.id))
                }
                guard !moments.isEmpty else { return .failure("There is no filmed scene at those times.") }
                return ToolResult(content: [.image(try await ContactSheet.jpeg(moments), mimeType: "image/jpeg")])
            },
            AuraTool("video_timeline", "The whole video as they see it: narration lines, captions, zooms and cuts, "
                     + "with ids, and times in seconds on their timeline.") { [unowned self] _ in
                .json(try await timeline.editor().digest())
            },
            AuraTool("video_edit", Self.editDescription,
                     properties: ["operations": ["type": "array", "items": ["type": "object"]]],
                     required: ["operations"]) { [unowned self] arguments in
                try refuseIfBusy()
                guard let operations = arguments["operations"]?.array, !operations.isEmpty else {
                    return .failure("operations must be a non-empty array.")
                }
                let json = String(decoding: try JSONEncoder().encode(operations), as: UTF8.self)
                return .json(edit(json, count: operations.count))
            },
            AuraTool("export_video", "Join every scene into the finished video. Returns a job.") { [unowned self] _ in
                try refuseIfBusy()
                return .json(job("Exporting the video") { [self] progress in
                    let output = try await timeline.export { progress(.running, $0) }
                    onExport(output)
                    return "Exported \(output.lastPathComponent)."
                })
            },
        ]
    }

    private struct SoundSummary: Encodable {
        let name: String
        /// A file the person added, not one of Aura's.
        let theirs: Bool
    }

    private struct SceneSummary: Encodable {
        let scene: String
        let number: Int
        let name: String
        let seconds: Double?
        /// Where it sits on the whole video.
        let start: Double?
        let end: Double?
        let narration: [String]
        /// The person's own recording rather than a take of a script.
        let theirRecording: Bool

        init(_ scene: VideoScene, span: TimeSpan?, narration: [String], theirRecording: Bool) {
            start = span.map { ($0.start * 100).rounded() / 100 }
            end = span.map { ($0.end * 100).rounded() / 100 }
            self.scene = scene.id
            number = scene.order
            name = scene.name
            seconds = scene.take?.duration
            self.narration = narration
            self.theirRecording = theirRecording
        }
    }

    private func summary(_ scene: VideoScene) -> SceneSummary {
        let narration = store.animation(of: scene, in: id)?.lines.map(\.text) ?? store.script(of: scene, in: id)?.narration
        let span = timeline.places.first { $0.scene == scene.id }?.span
        guard let take = scene.take, take.source != nil else {
            return SceneSummary(scene, span: span, narration: narration ?? [], theirRecording: false)
        }
        let said = (try? SessionFolder.recorded(take.session, in: takes.directory))
            .flatMap { Transcript.load(from: $0.transcriptURL) }?.plainText
        return SceneSummary(scene, span: span, narration: said.map { [$0] } ?? [], theirRecording: true)
    }

    private func find(_ arguments: JSONValue) throws -> VideoScene {
        try find(arguments["scene"]?.string ?? "")
    }

    private func find(_ scene: String) throws -> VideoScene {
        let scenes = store.scenes(id)
        guard let found = scenes.first(where: { $0.id == scene }) else {
            throw StoryboardError.invalid("There is no scene \(scene). Scenes: \(scenes.map(\.id).joined(separator: ", ")).")
        }
        return found
    }

    private func record(_ script: SceneScript, at position: Int?) throws -> ToolJobs.Snapshot {
        let spec = try script.spec(id: id, origins: project().visitedOrigins)
        try prepareScene(id: script.scene, name: script.name, position: position)
        try store.saveScript(script, of: try find(script.scene), in: id)
        onScenesChanged(script.scene)

        return job("Recording scene: \(script.name)") { [self] progress in
            // The take opens the same browser profile, which only one browser can hold.
            await explorer.close()
            let risky = RiskyAction.labels(in: spec)
            let site = spec.startURL.host() ?? "this site"
            if risky.contains(where: { !allowedClicks.contains($0, on: site) }) {
                let what = risky.joined(separator: "”, “")
                progress(.waiting_for_person, "Waiting for you to allow “\(what)”")
                guard await mayClick(risky, on: site) else {
                    throw StoryboardError.invalid("They did not allow clicking “\(what)”. Leave that click out of the scene.")
                }
            }
            return try await keepTake(of: script.scene) { output, preview, narrationCache in
                let video = try await producer.record(
                    spec, profile: store.browserProfile(id), pages: store.pagesFolder(id), preview: preview,
                    narrationCache: narrationCache, output: output,
                    ask: { [weak self] in self?.request = $0 },
                    status: { [weak self] text in
                        progress(self?.request == nil ? .running : .waiting_for_person, text)
                    }
                )
                return SceneTake(session: video.take, duration: 0, script: script)
            }
        }
    }

    // MARK: - Making a scene, however it is filmed

    /// A reminder to ask before the first recording, given once.
    func askFirst(_ tool: String) -> ToolResult? {
        guard !remindedToAsk, !hasAsked(), store.scenes(id).isEmpty else { return nil }
        remindedToAsk = true
        return .failure("Before the first recording, check what they mean with ask_user. If they told you "
                        + "not to ask, or you truly have nothing to ask, call \(tool) again.")
    }

    /// Why this scene may not be recorded again, if they have edited it by hand.
    func refuseToReplaceHandEdits(_ scene: String, _ arguments: JSONValue) async throws -> ToolResult? {
        // Picks up what they changed just now.
        try await timeline.sync()
        guard arguments["replace_hand_edits"]?.bool != true,
              store.scenes(id).first(where: { $0.id == scene })?.take?.handEdited == true else { return nil }
        return .failure("They edited this scene by hand, and recording it again loses those edits. Ask them "
                        + "with ask_user; if they agree, record it again with replace_hand_edits true.")
    }

    /// Makes the scene, at `position` if it is new, so its script has a place before it is filmed.
    func prepareScene(id sceneID: String, name: String, position: Int?) throws {
        let existing = store.scenes(id)
        let isNew = !existing.contains { $0.id == sceneID }
        var scene = existing.first { $0.id == sceneID } ?? VideoScene(id: sceneID, name: name, order: existing.count + 1)
        scene.name = name
        try store.save(scene, in: id)
        if isNew, let position, position >= 1, position <= existing.count {
            var ids = existing.map(\.id)
            ids.insert(scene.id, at: position - 1)
            try store.reorder(ids, in: id)
        }
    }

    func saveScript(animation script: StageScript) throws {
        try store.saveScript(animation: script, of: try find(script.scene), in: id)
        onScenesChanged(script.scene)
    }

    /// Films into the scene's next video and makes that its take.
    /// - Parameter film: given where to write the video, the live picture and the narration cache.
    func keepTake(
        of sceneID: String, preview: Bool = true,
        film: (URL, URL?, URL) async throws -> SceneTake
    ) async throws -> String {
        let scene = try find(sceneID)
        let previous = scene.take
        let file = scene.nextTakeFile
        let output = store.folder(of: scene, in: id).appendingPathComponent(file)
        var take = try await film(output, preview ? store.liveView(id) : nil, store.narrationCache(id))
        if let previous {
            try MusicBeds.carry(from: previous, to: take.session, recordings: takes.directory)
        }
        var finished = try find(sceneID)
        take.file = file
        take.duration = try await AVURLAsset(url: output).load(.duration).seconds
        finished.add(take)
        try store.save(finished, in: id)
        onScenesChanged(finished.id)
        return "Recorded scene \(finished.order) (\(finished.name)), \(Int(take.duration.rounded())) seconds."
    }

    private func edit(_ operations: String, count: Int) -> ToolJobs.Snapshot {
        job("Editing the video") { [self] progress in
            progress(.running, "Applying the edits")
            let problems = try await timeline.agentEdit { try await $0.apply(operations, count: count) }
            onScenesChanged(nil)
            return (["Edited the video."] + problems).joined(separator: " ")
        }
    }

    static let editDescription = """
    Edit the video without re-recording it. Returns a job. Times are seconds on the whole video's \
    timeline; take them and ids from video_timeline. Operations:
    {"op":"set_narration","id":"<narration id>","t":<s>,"text":"<new words>"}
    {"op":"remove_narration","ids":["<narration id>"]}
    A line longer than its gap pauses the picture until it finishes. Changing only a line's "t" moves it.
    {"op":"set_zoom","start":<s>,"end":<s>,"rect":{"x":0-1,"y":0-1,"width":0.25-1,"height":0.25-1}} (width = height; add "id" to change one)
    {"op":"remove_zooms","ids":["<zoom id>"]}
    {"op":"set_cursor_style","visible":true,"scale":0.5-3,"ripple":true}
    {"op":"remove_range","start":<s>,"end":<s>}
    {"op":"exclude_words","words":[{"id":<i>,"start":<s>,"end":<e>,"text":"<t>"}]} (from video_timeline's words)
    {"op":"replace_speech","start":<s>,"end":<s>,"text":"<new words>"} (re-speaks what they said there, in their voice)
    {"op":"set_lane_gain","lane":"microphone"|"system_audio","t":<s>,"gain":0-1}
    {"op":"set_lane_studio_sound","lane":"microphone","enabled":true} (removes background noise)
    {"op":"set_effect","sound":"<name from list_sounds>","t":<s>,"gain":0-1} (add a sound effect; with "id" from \
    video_timeline's sound.effects, move it or change its level)
    {"op":"remove_effects","ids":["<effect id>"]}
    {"op":"set_volume_range","lane":"effects"|"system_audio"|"microphone","start":<s>,"end":<s>,\
    "kind":"level"|"fade_in"|"fade_out","gain":0-1} (lower a stretch, gain 0 mutes; or fade it)
    {"op":"remove_volume_ranges","ids":["<volume range id>"]}
    {"op":"set_lane_ducking","lane":"effects"|"system_audio","enabled":true} (lower it while someone speaks; effects do already)
    On a scene you scripted, changing what happens on screen or adding a line needs record_scene.
    """

    static let sceneSchema: JSONValue = [
        "type": "object",
        "required": ["scene", "name", "start_url", "steps"],
        "properties": [
            "scene": ["type": "string", "description": "Short lowercase id, e.g. sign_in."],
            "name": ["type": "string"],
            "start_url": ["type": "string", "description": "Each scene starts fresh at this address."],
            "intro": ["type": "string", "description": "Spoken before the first step."],
            "outro": ["type": "string", "description": "Spoken after the last step."],
            "shown": ["type": "array", "items": ["type": "string"], "description":
                "Parts already on screen when the scene begins, such as those earlier scenes drew."],
            "sound": ["type": "boolean", "description":
                "Record what the page plays. Set it when the page has sound worth keeping."],
            "drawing_sounds": ["type": "boolean", "description":
                "Pen and pop sounds as drawings appear, only when they want drawing sounds."],
            "steps": [
                "type": "array",
                "items": [
                    "type": "object",
                    "required": ["action"],
                    "properties": [
                        "action": ["type": "string", "enum": ["click", "type", "press", "scroll", "wait", "goto", "sign_in", "draw", "trace"]],
                        "ids": ["type": "array", "items": ["type": "string"], "description":
                            "draw and trace: parts of a page from draw_diagram, draw_board or data-draw."],
                        "target": ["type": "object", "description": "From browser_look, for click and type."],
                        "text": ["type": "string"], "key": ["type": "string"], "url": ["type": "string"],
                        "y": ["type": "number"], "seconds": ["type": "number"],
                        "say": ["type": "string", "description": "What the narrator says during this step."],
                        "zoom": ["type": "boolean", "description": "Zoom in on the target."],
                        "highlight": ["type": "boolean", "description": "Ripple on a click (default true)."],
                        "expect_url": ["type": "string", "description": "Path the page should be on after it, e.g. /dashboard."],
                        "done_when": ["type": "object", "description":
                            "sign_in only: {\"visible\": {target}} or {\"url\": \"/path\"} true once signed in."],
                    ],
                ],
            ],
        ],
    ]
}
