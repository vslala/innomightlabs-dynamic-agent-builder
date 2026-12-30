import AgentKit
import Foundation

/// Animated scenes: filming them, and the library of what they are made from.
@MainActor
struct AnimationTools {
    /// The toolbox these tools act through: its jobs, its scenes and its conversation.
    unowned let toolbox: StudioToolbox
    let producer: AnimationProducer

    private var library: AssetLibrary { producer.library }

    private static let topics = [
        "scene": "the fields of an animated scene", "choreography": "strikes, waves, sweeps and other one-line action",
        "crowd": "up to 150 of one character", "camera": "shots; without them the camera follows by itself",
        "effects": "flashes, bursts, titles, sprites", "character": "designing a character", "motion": "writing a new move",
        "set": "designing a place", "prop": "designing a model from shapes", "sprite": "drawing a flat picture in SVG",
        "combo": "saving choreography to reuse",
    ]

    private static let kindSchema: JSONValue = ["type": "string", "enum": .array(AssetKind.allCases.map { .string($0.rawValue) })]
    private static let sceneSchema: JSONValue = [
        "type": "object", "required": ["scene", "duration", "cast"],
        "description": "An animated scene; see stage_guide.",
    ]

    var filming: [AuraTool] {
        [
            AuraTool("stage_guide", "How to write animated scenes and design assets, one topic at a time. Topics: "
                     + Self.topics.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
                     + ". Read scene, choreography and crowd before your first fight.",
                     properties: ["topics": ["type": "array", "items": ["type": "string"]]], required: ["topics"]) { [producer] arguments in
                let wanted = (arguments["topics"]?.array ?? []).compactMap(\.string)
                let unknown = wanted.filter { Self.topics[$0] == nil }
                if wanted.isEmpty || !unknown.isEmpty {
                    return .failure("topics are: \(Self.topics.keys.sorted().joined(separator: ", ")).")
                }
                let guide = try await producer.guide()
                return .json(JSONValue.object(Dictionary(uniqueKeysWithValues: wanted.compactMap { topic in
                    guide[topic].map { (topic, $0) }
                })))
            },
            AuraTool("preview_animation", "Moments of an animated scene as one picture, without filming: check the "
                     + "staging, poses and camera. Also lists the key moments with their times, and what would look wrong.",
                     properties: [
                        "scene": Self.sceneSchema,
                        "times": ["type": "array", "items": ["type": "number"], "description": "Video seconds; up to 12."],
                     ], required: ["scene"]) { [producer] arguments in
                let script = try StageScript(arguments["scene"] ?? .null)
                let times = arguments["times"]?.array?.compactMap(\.number)
                let found = try await producer.preview(script, times: times?.isEmpty == false ? times : nil)
                var result = ToolResult.json(Previewed(found.report))
                result.content.append(.image(found.picture, mimeType: "image/jpeg"))
                return result
            },
            AuraTool("record_animation", "Film an animated scene, with its voices and sounds. A scene with an existing "
                     + "id is filmed again in its place. Characters, sets and moves written out in it are saved to the "
                     + "library. Returns a job.",
                     properties: [
                        "scene": Self.sceneSchema,
                        "position": ["type": "integer", "description": "1-based place for a new scene."],
                        "replace_hand_edits": ["type": "boolean", "description":
                            "Set only after they agreed to lose their own edits to this scene."],
                     ], required: ["scene"]) { [toolbox] arguments in
                try toolbox.refuseIfBusy()
                if let reminder = toolbox.askFirst("record_animation") { return reminder }
                let script = try StageScript(arguments["scene"] ?? .null)
                if let refusal = try await toolbox.refuseToReplaceHandEdits(script.scene, arguments) { return refusal }
                return .json(try record(script, at: arguments["position"]?.number.map(Int.init)))
            },
        ]
    }

    var librarian: [AuraTool] {
        let name: JSONValue = ["type": "string", "description": "A name, or name@version."]
        return [
            AuraTool("list_library", "What the library holds, newest versions, one line each.",
                     properties: ["kind": Self.kindSchema, "query": ["type": "string", "description": "Words to match."]]) { [library] arguments in
                let words = (arguments["query"]?.string ?? "").lowercased().split(separator: " ")
                let found = library.latest(arguments["kind"]?.string.flatMap(AssetKind.init)).filter { asset in
                    let text = "\(asset.name) \(asset.description) \(asset.project ?? "")".lowercased()
                    return words.allSatisfy { text.contains($0) }
                }
                return .text(found.isEmpty ? "Nothing matches." : found.map {
                    "\($0.kind.rawValue) \($0.reference): \($0.description)"
                }.joined(separator: "\n"))
            },
            AuraTool("get_asset", "A library asset's recipe, to reuse or improve.",
                     properties: [
                        "kind": Self.kindSchema, "name": name,
                        "picture": ["type": "boolean", "description":
                            "Also see it. Costs much more, so only when the description does not settle it."],
                     ], required: ["kind", "name"]) { arguments in
                let asset = try library.load(try Self.kind(arguments), arguments["name"]?.string ?? "")
                var result = ToolResult.json(Full(asset))
                if arguments["picture"]?.bool == true {
                    result.content.append(.image(try await picture(of: asset), mimeType: "image/jpeg"))
                }
                return result
            },
            AuraTool("save_asset", "Save a character, motion, set, prop, sprite or combo you designed, for this and "
                     + "later videos. Saving a name again adds a new version and keeps the old. It is drawn first, and "
                     + "you get the picture: look at it, and improve it until it is right.",
                     properties: [
                        "kind": Self.kindSchema, "name": ["type": "string", "description": "Lowercase, such as vesper."],
                        "description": ["type": "string", "description": .string(
                            "How it will be chosen later without its picture: \(AssetLibrary.goodDescription).")],
                        "content": ["type": "object"],
                     ], required: ["kind", "name", "description", "content"]) { arguments in
                try await save(arguments)
            },
        ]
    }

    private static func kind(_ arguments: JSONValue) throws -> AssetKind {
        guard let kind = arguments["kind"]?.string.flatMap(AssetKind.init) else {
            throw StoryboardError.invalid("kind is one of \(AssetKind.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return kind
    }

    private func save(_ arguments: JSONValue) async throws -> ToolResult {
        let kind = try Self.kind(arguments)
        let name = arguments["name"]?.string ?? ""
        guard AssetLibrary.isName(name) else { throw AssetLibrary.LibraryError.badName }
        guard let content = arguments["content"], case .object = content else { return .failure("content must be an object.") }
        let description = arguments["description"]?.string ?? ""
        // A model the person added stays with the character as it is restyled.
        let files = (try? library.load(kind, name))?.files ?? []
        let picture = try await producer.picture(of: kind, content: content, files: files)
        let saved = try library.save(
            kind, name: name, description: description, content: content,
            project: toolbox.projectTitle, thumbnail: picture)
        toolbox.libraryChanged()
        let warning = AssetLibrary.isDescriptive(description) ? [] : [AssetLibrary.descriptionWarning([name])]
        var result = ToolResult.text((["Saved \(saved.reference)."] + warning).joined(separator: " "))
        result.content.append(.image(picture, mimeType: "image/jpeg"))
        return result
    }

    // The one kept with it, drawn now for those that came with Aura.
    private func picture(of asset: LibraryAsset) async throws -> Data {
        if let thumbnail = asset.thumbnail { return try Data(contentsOf: thumbnail) }
        return try await producer.picture(of: asset.kind, content: asset.content, files: asset.files)
    }

    private func record(_ script: StageScript, at position: Int?) throws -> ToolJobs.Snapshot {
        let harvested = try script.harvested(into: library, project: toolbox.projectTitle)
        let script = harvested.script
        try toolbox.prepareScene(id: script.scene, name: script.name, position: position)
        try toolbox.saveScript(animation: script)
        return toolbox.job("Filming scene: \(script.name)") { [toolbox, producer] progress in
            var made: (video: FinishedVideo, script: StageScript, problems: [String])?
            let summary = try await toolbox.keepTake(of: script.scene, preview: true) { output, preview, narrationCache in
                let result = try await producer.record(
                    script, preview: preview, narrationCache: narrationCache, output: output
                ) { progress(.running, $0) }
                made = result
                return SceneTake(session: result.video.take, duration: 0, animation: result.script.json)
            }
            // A picture of what was new, so the library can be browsed.
            for asset in harvested.added {
                progress(.running, "Adding \(asset.name) to the library")
                if let picture = try? await producer.picture(of: asset.kind, content: asset.content, files: asset.files) {
                    try? producer.library.setThumbnail(picture, of: asset)
                }
            }
            toolbox.libraryChanged()
            let added = harvested.added.map(\.reference)
            let problems = made?.problems ?? []
            let warning = harvested.vague.isEmpty ? [] : [AssetLibrary.descriptionWarning(harvested.vague)]
            return ([summary] + (added.isEmpty ? [] : ["Saved to the library: \(added.joined(separator: ", "))."]) + warning
                    + (problems.isEmpty ? [] : ["Worth fixing:"] + problems)).joined(separator: " ")
        }
    }

    private struct Full: Encodable {
        let name: String
        let version: Int
        let description: String
        let content: JSONValue

        init(_ asset: LibraryAsset) {
            (name, version, description, content) = (asset.name, asset.version, asset.description, asset.content)
        }
    }

    private struct Previewed: Encodable {
        let seconds: Double
        let moments: [String]
        let beats: [String: [Double]]
        let problems: [String]

        init(_ report: StageReport) {
            (seconds, moments, beats, problems) = (report.duration, report.moments ?? [], report.beats, report.problems)
        }
    }
}
