import AgentKit
import Foundation

enum StoryboardError: Error, LocalizedError, Equatable {
    case invalid(String)

    var errorDescription: String? {
        if case .invalid(let reason) = self { reason } else { nil }
    }
}

/// One scene's script as an agent writes it: what happens on screen and what is said, in order.
/// `spec` turns it into what the recorder replays. Pure.
struct SceneScript: Codable, Equatable, Sendable {
    struct Step: Codable, Equatable, Sendable {
        var action: String
        var target: LocatorCandidate?
        var url: URL?
        var text: String?
        var key: String?
        var y: Double?
        var seconds: Double?
        var say: String?
        var zoom: Bool?
        var highlight: Bool?
        var expect_url: String?
        var done_when: Expectation?
        var ids: [String]?
    }

    /// Stable, lowercase: names the scene's folder and is how tools refer to it.
    var scene: String
    var name: String
    var start_url: URL
    var intro: String?
    var outro: String?
    var steps: [Step]
    /// Parts of a written page already drawn when the scene begins.
    var shown: [String]?
    /// Record what the page plays.
    var sound: Bool?
    /// Pen and pop sounds as drawings appear.
    var drawing_sounds: Bool?

    /// 16:9, so a take fills a 4K frame.
    static let window = WindowSize(width: 1440, height: 810)
    private static let fields: Set<String> = [
        "scene", "name", "start_url", "intro", "outro", "steps", "shown", "sound", "drawing_sounds",
    ]
    private static let stepFields: Set<String> = [
        "action", "target", "url", "text", "key", "y", "seconds", "say", "zoom", "highlight", "expect_url", "done_when", "ids",
    ]

    /// Decodes strictly: a misspelt field is reported, not silently dropped.
    static func parse(_ value: JSONValue) throws -> SceneScript {
        guard case .object(let object) = value else { throw StoryboardError.invalid("The script must be an object.") }
        if let unknown = object.keys.first(where: { !fields.contains($0) }) {
            throw StoryboardError.invalid("A scene has no field \(unknown).")
        }
        for (index, step) in (object["steps"]?.array ?? []).enumerated() {
            if case .object(let step) = step, let unknown = step.keys.first(where: { !stepFields.contains($0) }) {
                throw StoryboardError.invalid("Step \(index + 1) has no field \(unknown).")
            }
        }
        let script: SceneScript
        do {
            script = try JSONDecoder().decode(SceneScript.self, from: JSONEncoder().encode(value))
        } catch let error as DecodingError {
            throw StoryboardError.invalid(describe(error))
        }
        guard script.scene.wholeMatch(of: /[a-z0-9_]{1,40}/) != nil else {
            throw StoryboardError.invalid("scene must be a short lowercase id like sign_in (letters, digits, _).")
        }
        return script
    }

    func spec(id: UUID, origins: [String]) throws -> DemoSpec {
        guard !steps.isEmpty else { throw StoryboardError.invalid("A scene needs at least one step.") }
        let startOrigin = try DemoSpec.origin(of: start_url)
        let spec = DemoSpec(
            id: id, title: name, startURL: start_url,
            allowedOrigins: Array(Set(origins + [startOrigin, Pages.origin])).sorted(),
            window: Self.window, intro: intro, outro: outro, shown: shown,
            steps: try steps.enumerated().map { try demoStep($0.element, number: $0.offset + 1) },
            sound: sound, drawingSounds: drawing_sounds
        )
        do {
            try spec.validate()
        } catch {
            throw StoryboardError.invalid(error.localizedDescription)
        }
        return spec
    }

    /// The script as a person reads it: each action, with what is said over it.
    func markdown(number: Int) -> String {
        var lines = ["# Scene \(number): \(name)", "", "Starts at \(start_url.absoluteString)", ""]
        if sound == true { lines += ["Records the page's sound.", ""] }
        if let intro { lines += ["> \(intro)", ""] }
        for (index, step) in steps.enumerated() {
            lines.append("\(index + 1). \(Self.describe(step))")
            if let say = step.say { lines.append("   > \(say)") }
        }
        if let outro { lines += ["", "> \(outro)"] }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Everything said in this scene.
    var narration: [String] {
        ([intro] + steps.map(\.say) + [outro]).compactMap { $0 }
    }

    static func describe(_ step: Step) -> String {
        let element = step.target.map { "“\($0.name ?? $0.text ?? $0.testId ?? $0.css ?? "")”" } ?? ""
        return switch step.action {
        case "click": "Click \(element)\(step.zoom == true ? " (zoom in)" : "")"
        case "type": "Type “\(step.text ?? "")” into \(element)"
        case "press": "Press \(step.key ?? "")"
        case "scroll": "Scroll to \(Int(step.y ?? 0))"
        case "wait": "Hold for \(step.seconds ?? 0) s"
        case "goto": "Go to \(step.url?.absoluteString ?? "")"
        case "sign_in": "Sign in (not filmed)"
        case "draw": "Draw \((step.ids ?? []).joined(separator: ", "))\(step.zoom == true ? " (zoom in)" : "")"
        case "trace": "Trace \((step.ids ?? []).joined(separator: ", "))"
        default: step.action
        }
    }

    private func demoStep(_ step: Step, number: Int) throws -> DemoStep {
        func need<T>(_ value: T?, _ field: String) throws -> T {
            guard let value else { throw StoryboardError.invalid("Step \(number) (\(step.action)) needs \(field).") }
            return value
        }
        let target = step.target.map { ElementTarget(candidates: [$0]) }
        let action: DemoAction
        switch step.action {
        case "click": action = .click(try need(target, "a target"))
        case "type": action = .fill(try need(target, "a target"), value: .literal(try need(step.text, "text")))
        case "press": action = .press(key: try need(step.key, "a key"))
        case "scroll": action = .scroll(to: ScrollPosition(x: 0, y: try need(step.y, "y")))
        case "wait": action = .wait(seconds: try need(step.seconds, "seconds"))
        case "goto": action = .goto(try need(step.url, "a url"))
        case "draw": action = .draw(ids: try need(step.ids, "ids"))
        case "trace": action = .trace(ids: try need(step.ids, "ids"))
        case "sign_in":
            guard step.say == nil else {
                throw StoryboardError.invalid("Step \(number): signing in is not filmed, so put its line on the step before or after.")
            }
            action = .signIn(doneWhen: try need(step.done_when, "done_when, something only a signed-in page shows"))
        default:
            throw StoryboardError.invalid("Step \(number): there is no action \(step.action).")
        }
        return DemoStep(
            id: "s\(number)", action: action, intent: step.say ?? "\(step.action) step \(number)",
            expect: step.expect_url.map { Expectation(url: $0) },
            narration: step.say,
            zoom: step.zoom == true && (target != nil || !action.drawingIDs.isEmpty) ? .target : .none,
            emphasis: step.action == "click" && step.highlight != false ? .ripple : .none
        )
    }

    private static func describe(_ error: DecodingError) -> String {
        let context: DecodingError.Context
        switch error {
        case .keyNotFound(let key, let found):
            return "\(path(found.codingPath)) is missing \(key.stringValue)."
        case .typeMismatch(_, let found), .valueNotFound(_, let found), .dataCorrupted(let found):
            context = found
        @unknown default:
            return "The script could not be read."
        }
        return "\(path(context.codingPath)): \(context.debugDescription)"
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.isEmpty ? "The script" : keys.map { $0.intValue.map { "step \($0 + 1)" } ?? $0.stringValue }.joined(separator: " ")
    }
}
