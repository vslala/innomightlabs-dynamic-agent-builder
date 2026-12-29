import AgentKit
import Foundation

enum StoryboardError: Error, LocalizedError, Equatable {
    case invalid(String)

    var errorDescription: String? {
        if case .invalid(let reason) = self { reason } else { nil }
    }
}

/// The storyboard as an agent writes it: what happens on screen and what is said, in the order it
/// happens. `spec` turns it into what the recorder replays. Pure.
struct StoryboardDraft: Codable, Equatable {
    struct Step: Codable, Equatable {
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
    }

    var title: String
    var start_url: URL
    var intro: String?
    var outro: String?
    var steps: [Step]

    static let window = WindowSize(width: 1440, height: 900)
    private static let fields: Set<String> = ["title", "start_url", "intro", "outro", "steps"]
    private static let stepFields: Set<String> = [
        "action", "target", "url", "text", "key", "y", "seconds", "say", "zoom", "highlight", "expect_url", "done_when",
    ]

    /// Decodes strictly: a misspelt field is reported, not silently dropped.
    static func parse(_ value: JSONValue) throws -> StoryboardDraft {
        guard case .object(let object) = value else { throw StoryboardError.invalid("The storyboard must be an object.") }
        if let unknown = object.keys.first(where: { !fields.contains($0) }) {
            throw StoryboardError.invalid("The storyboard has no field \(unknown).")
        }
        for (index, step) in (object["steps"]?.array ?? []).enumerated() {
            if case .object(let step) = step, let unknown = step.keys.first(where: { !stepFields.contains($0) }) {
                throw StoryboardError.invalid("Step \(index + 1) has no field \(unknown).")
            }
        }
        do {
            return try JSONDecoder().decode(StoryboardDraft.self, from: JSONEncoder().encode(value))
        } catch let error as DecodingError {
            throw StoryboardError.invalid(describe(error))
        }
    }

    func spec(id: UUID, origins: [String]) throws -> DemoSpec {
        guard !steps.isEmpty else { throw StoryboardError.invalid("A storyboard needs at least one step.") }
        let startOrigin = try DemoSpec.origin(of: start_url)
        let spec = DemoSpec(
            id: id, title: title, startURL: start_url,
            allowedOrigins: Array(Set(origins + [startOrigin])).sorted(),
            window: Self.window, intro: intro, outro: outro,
            steps: try steps.enumerated().map { try demoStep($0.element, number: $0.offset + 1) }
        )
        do {
            try spec.validate()
        } catch {
            throw StoryboardError.invalid(error.localizedDescription)
        }
        return spec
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
        case "sign_in":
            guard step.say == nil else {
                throw StoryboardError.invalid("Step \(number): signing in is not filmed, so put its line on the step before or after.")
            }
            action = .signIn(doneWhen: try need(step.done_when, "done_when, something only a signed-in page shows"))
        default:
            throw StoryboardError.invalid("Step \(number): there is no action \(step.action).")
        }
        let clicks = step.action == "click"
        return DemoStep(
            id: "s\(number)", action: action, intent: step.say ?? "\(step.action) step \(number)",
            expect: step.expect_url.map { Expectation(url: $0) },
            narration: step.say,
            zoom: step.zoom == true && target != nil ? .target : .none,
            emphasis: clicks && step.highlight != false ? .ripple : .none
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
            return "The storyboard could not be read."
        }
        return "\(path(context.codingPath)): \(context.debugDescription)"
    }

    private static func path(_ keys: [CodingKey]) -> String {
        keys.isEmpty ? "The storyboard" : keys.map { $0.intValue.map { "step \($0 + 1)" } ?? $0.stringValue }.joined(separator: " ")
    }
}
