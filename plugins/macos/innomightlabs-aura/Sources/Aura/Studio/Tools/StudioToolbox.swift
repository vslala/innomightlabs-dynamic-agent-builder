import AgentKit
import Foundation

/// The tools one project's agent works with: explore the site, record from a storyboard, edit the
/// result. Nothing here hands the agent a credential.
@MainActor
final class StudioToolbox: ObservableObject {
    /// Something waiting on the person, shown in the project's chat.
    @Published var request: PersonRequest?
    @Published private(set) var activity: String?
    var onVideo: (FinishedVideo, String) -> Void = { _, _ in }
    var onProjectChange: ((inout StudioProject) -> Void) -> Void = { _ in }

    private let project: () -> StudioProject
    private let store: ProjectStore
    private let producer: VideoProducer
    private let vault: any CredentialStoring
    private let explorer: BrowserExplorer
    private let jobs = ToolJobs()

    init(
        project: @escaping () -> StudioProject, store: ProjectStore, producer: VideoProducer,
        vault: any CredentialStoring, explorer: BrowserExplorer
    ) {
        self.project = project
        self.store = store
        self.producer = producer
        self.vault = vault
        self.explorer = explorer
        explorer.onVisit = { [weak self] origin in
            self?.onProjectChange { project in
                if !project.visitedOrigins.contains(origin) { project.visitedOrigins.append(origin) }
            }
        }
    }

    /// Ends everything in progress: the browser, a take, waiting prompts.
    func shutdown() async {
        jobs.cancelAll()
        pendingAnswer?(nil)
        request = nil
        await explorer.close()
    }

    var tools: [AuraTool] { browserTools + videoTools }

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
                .json(try await explorer.perform(.click(try element(arguments))))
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
                let y = number(arguments["y"]) ?? 0
                return .json(try await explorer.perform(.scroll(to: ScrollPosition(x: 0, y: y))))
            },
            AuraTool("browser_sign_in", "Sign in on the login form now showing, with the person's saved sign-in "
                     + "(Aura asks them if there is none). Returns a job.") { [unowned self] _ in
                .json(signIn())
            },
            AuraTool("browser_sign_out", "Forget cookies and storage, so the signed-out path can be explored.") { [unowned self] _ in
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

    private func number(_ value: JSONValue?) -> Double? {
        switch value {
        case .int(let number): Double(number)
        case .double(let number): number
        default: nil
        }
    }

    private func signIn() -> ToolJobs.Snapshot {
        jobs.start { [unowned self] progress in
            let host = try await explorer.signInHost()
            var credential = try vault.credential(for: host)
            let isNew = credential == nil
            if credential == nil {
                progress(.waiting_for_person, "Waiting for the person to sign in to \(host)")
                credential = await askForCredential(host)
            }
            guard let credential else { throw ProductionError.stopped }
            progress(.running, "Signing in")
            guard try await explorer.signIn(credential, host: host) else {
                if !isNew { try vault.forget(host: host) }
                throw StoryboardError.invalid(
                    "That sign-in did not work\(isNew ? "" : ", so the saved one was forgotten"). Ask the person to check it, then try again.")
            }
            if isNew { try vault.save(credential, for: host) }
            return "Signed in on \(host)."
        }
    }

    /// Waits for the sign-in card. `shutdown` gives up on it, so a stopped job never hangs.
    private func askForCredential(_ host: String) async -> Credential? {
        await withCheckedContinuation { continuation in
            let answer: (Credential?) -> Void = { [weak self] credential in
                guard let self, pendingAnswer != nil else { return }
                pendingAnswer = nil
                request = nil
                continuation.resume(returning: credential)
            }
            pendingAnswer = answer
            request = .signIn(host: host) { answer($0) }
        }
    }

    private var pendingAnswer: ((Credential?) -> Void)?

    // MARK: - Video

    private var videoTools: [AuraTool] {
        [
            AuraTool("record_video", "Rehearse and record a video from a storyboard, narrated and rendered. Returns a job.",
                     properties: ["storyboard": StudioToolbox.storyboardSchema], required: ["storyboard"]) { [unowned self] arguments in
                guard !jobs.isBusy else { return .failure("Something is still running; wait for it with job_status.") }
                let draft = try StoryboardDraft.parse(arguments["storyboard"] ?? .null)
                let spec = try draft.spec(id: project().id, origins: project().visitedOrigins)
                try JSONEncoder().encode(draft).write(to: store.storyboard(project().id), options: .atomic)
                return .json(record(spec, title: draft.title))
            },
            AuraTool("get_storyboard", "The storyboard of the latest recording.") { [unowned self] _ in
                guard let data = try? Data(contentsOf: store.storyboard(project().id)) else {
                    return .failure("Nothing has been recorded in this project yet.")
                }
                return .text(String(decoding: data, as: UTF8.self))
            },
            AuraTool("video_timeline", "The latest recording's timeline: narration lines, zooms and captions, with ids and times.") { [unowned self] _ in
                .json(try await latestTake().digest())
            },
            AuraTool("video_edit", StudioToolbox.editDescription,
                     properties: ["operations": ["type": "array", "items": ["type": "object"]]],
                     required: ["operations"]) { [unowned self] arguments in
                guard let operations = arguments["operations"]?.array, !operations.isEmpty else {
                    return .failure("operations must be a non-empty array.")
                }
                guard !jobs.isBusy else { return .failure("Something is still running; wait for it with job_status.") }
                let json = String(decoding: try JSONEncoder().encode(operations), as: UTF8.self)
                return .json(edit(try latestTake(), operations: json, count: operations.count))
            },
            AuraTool("job_status", "Wait for a job: returns when it ends, or after wait_seconds (at most 40).",
                     properties: ["job_id": ["type": "string"], "wait_seconds": ["type": "number"]], required: ["job_id"]) { [unowned self] arguments in
                let id = arguments["job_id"]?.string ?? ""
                guard let job = await jobs.wait(id, seconds: number(arguments["wait_seconds"]) ?? ToolJobs.longestWait) else {
                    return .failure("There is no job \(id).")
                }
                return .json(job)
            },
        ]
    }

    private func latestTake() throws -> TakeEditor {
        guard let take = project().latestTake,
              let folder = SessionFolder.existingSessions().first(where: { $0.id == take }) else {
            throw StoryboardError.invalid("There is no recording yet. Use record_video first.")
        }
        return TakeEditor(folder: folder)
    }

    private func nextVideo() -> URL {
        let folder = store.videos(project().id)
        let count = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count { $0.hasSuffix(".mp4") } ?? 0
        return folder.appendingPathComponent("video-\(count + 1).mp4")
    }

    private func record(_ spec: DemoSpec, title: String) -> ToolJobs.Snapshot {
        jobs.start { [unowned self] progress in
            // The take opens the same browser profile, which only one browser can hold.
            await explorer.close()
            let id = project().id
            let video = try await producer.record(
                spec, profile: store.browserProfile(id), narrationCache: store.narrationCache(id), output: nextVideo(),
                ask: { [weak self] in self?.request = $0 },
                status: { [weak self] text in
                    self?.activity = text
                    progress(self?.request == nil ? .running : .waiting_for_person, text)
                }
            )
            onProjectChange { $0.latestTake = video.take }
            onVideo(video, title)
            return "Recorded \(video.steps) steps. The video is in the chat: \(video.file.lastPathComponent)."
        }
    }

    private func edit(_ take: TakeEditor, operations: String, count: Int) -> ToolJobs.Snapshot {
        jobs.start { [unowned self] progress in
            progress(.running, "Applying the edits")
            let problems = try await take.apply(operations, count: count)
            progress(.running, "Rendering the video")
            let output = nextVideo()
            try await take.render(to: output)
            onVideo(FinishedVideo(file: output, take: take.folder.id, steps: 0), "Edited video")
            return (["Edited video added to the chat: \(output.lastPathComponent)."] + problems).joined(separator: " ")
        }
    }

    static let editDescription = """
    Edit the latest recording without re-recording, then render a new video. Returns a job. Times \
    are seconds in the recording; take them and ids from video_timeline. Operations:
    {"op":"set_narration","id":"<narration id>","t":<s>,"text":"<new words>"}
    {"op":"remove_narration","ids":["<narration id>"]}
    {"op":"set_zoom","start":<s>,"end":<s>,"rect":{"x":0-1,"y":0-1,"width":0.25-1,"height":0.25-1}} (width = height; add "id" to change one)
    {"op":"remove_zooms","ids":["<zoom id>"]}
    {"op":"set_cursor_style","visible":true,"scale":0.5-3,"ripple":true}
    {"op":"remove_range","start":<s>,"end":<s>}
    Changing what happens on screen needs record_video with a changed storyboard.
    """

    static let storyboardSchema: JSONValue = [
        "type": "object",
        "required": ["title", "start_url", "steps"],
        "properties": [
            "title": ["type": "string"],
            "start_url": ["type": "string"],
            "intro": ["type": "string", "description": "Spoken before the first step."],
            "outro": ["type": "string", "description": "Spoken after the last step."],
            "steps": [
                "type": "array",
                "items": [
                    "type": "object",
                    "required": ["action"],
                    "properties": [
                        "action": ["type": "string", "enum": ["click", "type", "press", "scroll", "wait", "goto", "sign_in"]],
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
