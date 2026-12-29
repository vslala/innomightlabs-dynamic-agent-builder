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
    /// A scene was recorded, edited, moved or removed. The id is the one to show.
    var onScenesChanged: (String?) -> Void = { _ in }
    var onExport: (URL) -> Void = { _ in }
    var onProjectChange: ((inout StudioProject) -> Void) -> Void = { _ in }

    let log: ActivityLog

    private let project: () -> StudioProject
    private let store: ProjectStore
    private let producer: VideoProducer
    private let vault: any CredentialStoring
    private let explorer: BrowserExplorer
    private let takes: TakeLibrary
    private let jobs = ToolJobs()

    init(
        project: @escaping () -> StudioProject, store: ProjectStore, producer: VideoProducer,
        vault: any CredentialStoring, explorer: BrowserExplorer, takes: TakeLibrary
    ) {
        self.project = project
        self.store = store
        self.producer = producer
        self.vault = vault
        self.explorer = explorer
        self.takes = takes
        log = ActivityLog(file: store.folder(project().id).appendingPathComponent("activity.json"))
        explorer.onVisit = { [weak self] origin in
            self?.onProjectChange { project in
                if !project.visitedOrigins.contains(origin) { project.visitedOrigins.append(origin) }
            }
        }
    }

    private var id: UUID { project().id }
    private var video: ProjectVideo { ProjectVideo(store: store, project: id, takes: takes) }

    /// Ends everything in progress: the browser, a take, waiting prompts.
    func shutdown() async {
        jobs.cancelAll()
        pendingAnswer?(nil)
        request = nil
        await explorer.close()
    }

    var tools: [AuraTool] { browserTools + sceneTools + [jobStatus] }
    var isBusy: Bool { jobs.isBusy }

    /// Logs a call for the action panel, and returns what to do with its result. Waiting on a job
    /// is not logged: the job's own entry shows its progress.
    func observe(_ tool: String, _ arguments: JSONValue) -> (ToolResult) -> Void {
        guard tool != "job_status" else { return { _ in } }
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

    private static let jobTools: Set<String> = ["browser_sign_in", "record_scene", "video_edit", "export_video"]
    private static let titles = [
        "browser_open": "Open page", "browser_look": "Look at the page", "browser_click": "Click",
        "browser_type": "Type", "browser_press": "Press key", "browser_scroll": "Scroll",
        "browser_sign_in": "Sign in", "browser_sign_out": "Sign out", "list_scenes": "Read the scene list",
        "record_scene": "Record scene", "get_script": "Read a script", "reorder_scenes": "Reorder scenes",
        "delete_scene": "Delete a scene", "video_timeline": "Read a timeline", "video_edit": "Edit scene",
        "export_video": "Export video",
    ]

    /// What the call was about, in a few words.
    private static func summary(_ arguments: JSONValue) -> String {
        if let target = arguments["target"] {
            return ["name", "text", "testId", "css", "role"].lazy.compactMap { target[$0]?.string }.first ?? ""
        }
        if let scene = arguments["scene"]?["name"]?.string { return scene }
        return ["url", "scene", "text", "key"].lazy.compactMap { arguments[$0]?.string }.first ?? ""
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

    private func number(_ value: JSONValue?) -> Double? {
        switch value {
        case .int(let number): Double(number)
        case .double(let number): number
        default: nil
        }
    }

    private func signIn() -> ToolJobs.Snapshot {
        job("Signing in") { [self] progress in
            let host = try await explorer.signInHost()
            var credential = try vault.credential(for: host)
            let isNew = credential == nil
            if credential == nil {
                progress(.waiting_for_person, "Waiting for you to sign in to \(host)")
                credential = await askForCredential(host)
            }
            guard let credential else { throw ProductionError.stopped }
            progress(.running, "Signing in on \(host)")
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

    // MARK: - Jobs

    private var jobStatus: AuraTool {
        AuraTool("job_status", "Wait for a job: returns when it ends, or after wait_seconds (at most 40).",
                 properties: ["job_id": ["type": "string"], "wait_seconds": ["type": "number"]], required: ["job_id"]) { [unowned self] arguments in
            let id = arguments["job_id"]?.string ?? ""
            guard let job = await jobs.wait(id, seconds: number(arguments["wait_seconds"]) ?? ToolJobs.longestWait) else {
                return .failure("There is no job \(id).")
            }
            return .json(job)
        }
    }

    /// Starts a job with its own line in the action panel, updated as it goes. Jobs capture the
    /// toolbox strongly, so it outlives a project closed while one is still ending.
    private func job(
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

    private func refuseIfBusy() throws {
        if jobs.isBusy { throw StoryboardError.invalid("Something is still running; wait for it with job_status.") }
    }

    // MARK: - Scenes

    private var sceneTools: [AuraTool] {
        let sceneID: JSONValue = ["type": "string", "description": "A scene id from list_scenes."]
        return [
            AuraTool("list_scenes", "The project's scenes in order, with length and narration.") { [unowned self] _ in
                .json(store.scenes(id).map { SceneSummary($0, narration: store.script(of: $0, in: id)?.narration ?? []) })
            },
            AuraTool("record_scene", "Rehearse and record one scene from its script, narrated and rendered. A scene "
                     + "with an existing id is re-recorded in its place. Returns a job.",
                     properties: ["scene": Self.sceneSchema,
                                  "position": ["type": "integer", "description": "1-based place for a new scene."]],
                     required: ["scene"]) { [unowned self] arguments in
                try refuseIfBusy()
                let script = try SceneScript.parse(arguments["scene"] ?? .null)
                return .json(try record(script, at: arguments["position"].flatMap(number).map(Int.init)))
            },
            AuraTool("get_script", "A scene's script.", properties: ["scene": sceneID], required: ["scene"]) { [unowned self] arguments in
                guard let script = store.script(of: try find(arguments), in: id) else { return .failure("It has no script.") }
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
            AuraTool("video_timeline", "A scene's timeline: narration lines, zooms and captions, with ids and times.",
                     properties: ["scene": sceneID], required: ["scene"]) { [unowned self] arguments in
                .json(try await takes.editor(try recording(of: try find(arguments))).digest())
            },
            AuraTool("video_edit", Self.editDescription,
                     properties: ["scene": sceneID, "operations": ["type": "array", "items": ["type": "object"]]],
                     required: ["scene", "operations"]) { [unowned self] arguments in
                try refuseIfBusy()
                guard let operations = arguments["operations"]?.array, !operations.isEmpty else {
                    return .failure("operations must be a non-empty array.")
                }
                let json = String(decoding: try JSONEncoder().encode(operations), as: UTF8.self)
                return .json(try edit(try find(arguments), operations: json, count: operations.count))
            },
            AuraTool("export_video", "Join every scene into the finished video. Returns a job.") { [unowned self] _ in
                try refuseIfBusy()
                return .json(job("Exporting the video") { [self] progress in
                    let output = try await video.export { progress(.running, $0) }
                    onExport(output)
                    return "Exported \(output.lastPathComponent)."
                })
            },
        ]
    }

    private struct SceneSummary: Encodable {
        let scene: String
        let number: Int
        let name: String
        let seconds: Double?
        let narration: [String]

        init(_ scene: VideoScene, narration: [String]) {
            self.scene = scene.id
            number = scene.order
            name = scene.name
            seconds = scene.take?.duration
            self.narration = narration
        }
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

    private func recording(of scene: VideoScene) throws -> String {
        guard let take = scene.take else { throw StoryboardError.invalid("\(scene.id) has not been recorded yet.") }
        return take.session
    }

    private func record(_ script: SceneScript, at position: Int?) throws -> ToolJobs.Snapshot {
        let spec = try script.spec(id: id, origins: project().visitedOrigins)
        let existing = store.scenes(id)
        let isNew = !existing.contains { $0.id == script.scene }
        var scene = existing.first { $0.id == script.scene }
            ?? VideoScene(id: script.scene, name: script.name, order: existing.count + 1)
        scene.name = script.name
        try store.save(scene, in: id)
        if isNew, let position, position >= 1, position <= existing.count {
            var ids = existing.map(\.id)
            ids.insert(scene.id, at: position - 1)
            try store.reorder(ids, in: id)
            scene = try find(script.scene)
        }
        try store.saveScript(script, of: scene, in: id)
        onScenesChanged(script.scene)

        return job("Recording scene: \(script.name)") { [self] progress in
            // The take opens the same browser profile, which only one browser can hold.
            await explorer.close()
            var scene = try find(script.scene)
            let file = scene.nextTakeFile
            let output = store.folder(of: scene, in: id).appendingPathComponent(file)
            let video = try await producer.record(
                spec, profile: store.browserProfile(id), narrationCache: store.narrationCache(id), output: output,
                ask: { [weak self] in self?.request = $0 },
                status: { [weak self] text in
                    progress(self?.request == nil ? .running : .waiting_for_person, text)
                }
            )
            scene = try find(script.scene)
            let duration = try await AVURLAsset(url: output).load(.duration).seconds
            scene.add(SceneTake(session: video.take, file: file, duration: duration))
            try store.save(scene, in: id)
            onScenesChanged(scene.id)
            return "Recorded scene \(scene.order) (\(scene.name)), \(Int(duration.rounded())) seconds."
        }
    }

    private func edit(_ scene: VideoScene, operations: String, count: Int) throws -> ToolJobs.Snapshot {
        let session = try recording(of: scene)
        let sceneID = scene.id
        let number = scene.order
        return job("Editing scene: \(scene.name)") { [self] progress in
            progress(.running, "Applying the edits")
            let problems = try await takes.editor(session).apply(operations, count: count)
            try await video.renderOutdated { progress(.running, $0) }
            onScenesChanged(sceneID)
            return (["Edited scene \(number)."] + problems).joined(separator: " ")
        }
    }

    static let editDescription = """
    Edit a scene without re-recording it, then render it again. Returns a job. Times are seconds in \
    that scene's recording; take them and ids from video_timeline. Operations:
    {"op":"set_narration","id":"<narration id>","t":<s>,"text":"<new words>"}
    {"op":"remove_narration","ids":["<narration id>"]}
    {"op":"set_zoom","start":<s>,"end":<s>,"rect":{"x":0-1,"y":0-1,"width":0.25-1,"height":0.25-1}} (width = height; add "id" to change one)
    {"op":"remove_zooms","ids":["<zoom id>"]}
    {"op":"set_cursor_style","visible":true,"scale":0.5-3,"ripple":true}
    {"op":"remove_range","start":<s>,"end":<s>}
    Changing what happens on screen needs record_scene with a changed script.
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
