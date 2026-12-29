import AgentKit
import Foundation

/// The pages an agent writes for a video, such as slides and diagrams: `project/pages/`, which
/// Aura's browser serves to itself. Nothing listens on the network.
enum Pages {
    /// A reserved name that no network resolves. Only Aura's browser answers it.
    static let origin = "https://pages.aura.invalid"
    static let maximumBytes = 1_000_000
    private static let textTypes: Set<String> = ["html", "css", "js", "svg", "json"]

    static func url(_ name: String) -> String { "\(origin)/\(name)" }

    /// What the drawing stage makes of a definition.
    enum Drawing: String {
        case diagram, board

        fileprivate var library: String { self == .diagram ? "mermaid.min.js" : "rough.js" }
    }

    /// A page that draws `definition` with Aura's stage. Written as data, so nothing in it can run.
    static func page(_ drawing: Drawing, definition: JSONValue) throws -> String {
        let data = String(decoding: try JSONEncoder().encode(definition), as: UTF8.self)
            .replacingOccurrences(of: "<", with: "\\u003c")
        return """
        <!doctype html>
        <meta charset="utf-8">
        <body>
        <script src="aura/\(drawing.library)"></script>
        <script src="aura/stage.js"></script>
        <script type="application/json" id="aura-definition">\(data)</script>
        <script>AuraStage.\(drawing.rawValue)()</script>

        """
    }

    /// A plain file name of a kind an agent may write: never a path.
    static func isWritable(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9_-][A-Za-z0-9_.-]{0,80}/) != nil
            && textTypes.contains((name as NSString).pathExtension.lowercased())
    }
}

extension ProjectStore {
    /// The picture of what the browser shows now. Gone when no browser is open.
    func liveView(_ project: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("aura-live-\(project.uuidString).jpg")
    }

    func pagesFolder(_ project: UUID) -> URL { folder(project).appendingPathComponent("pages", isDirectory: true) }

    /// Everything in the folder, including images the person put there.
    func pages(_ project: UUID) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(
            at: pagesFolder(project), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func writePage(_ name: String, content: String, in project: UUID) throws {
        guard Pages.isWritable(name) else {
            throw StoryboardError.invalid("name must be a plain file name ending .html, .css, .js, .svg or .json.")
        }
        guard content.utf8.count <= Pages.maximumBytes else { throw StoryboardError.invalid("That page is over 1 MB.") }
        try FileManager.default.createDirectory(at: pagesFolder(project), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: pagesFolder(project).appendingPathComponent(name), options: .atomic)
    }

    func page(_ name: String, in project: UUID) throws -> String {
        guard Pages.isWritable(name),
              let text = try? String(contentsOf: pagesFolder(project).appendingPathComponent(name), encoding: .utf8)
        else { throw StoryboardError.invalid("There is no page \(name).") }
        return text
    }
}
