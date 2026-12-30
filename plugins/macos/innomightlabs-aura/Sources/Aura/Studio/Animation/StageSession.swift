import AgentKit
import Foundation

/// A browser that can run the renderer of animated scenes.
protocol StageBrowsing: BrowserDriving {
    /// - Parameter output: the file a picture or encoded frames are written to.
    func scene(_ call: String, options: JSONValue, output: URL?) async throws -> StageAnswer
}

struct StageAnswer: Decodable, Sendable {
    /// JSON the renderer answered with.
    var answer: String?
    /// What is wrong with the scene, in words the agent can act on.
    var problem: String?
}

/// What the renderer found in a scene. Times are seconds on the video.
struct StageReport: Decodable, Equatable, Sendable {
    struct Line: Decodable, Equatable, Sendable {
        var at: Double
        var duration: Double
    }
    struct Sound: Decodable, Equatable, Sendable {
        var sound: String
        var at: Double
        var gain: Double
    }

    var duration: Double
    var frames: Int
    var fps: Int
    var lines: [Line]
    var sounds: [Sound]
    var beats: [String: [Double]]
    /// The moments that matter, such as "4.2 sweep hero > mob#3".
    var moments: [String]?
    /// What would look or sound wrong.
    var problems: [String]
}

/// One scene open in a hidden browser. `folder` holds `scene.json` and the files it names; the
/// browser serves them to itself.
@MainActor
final class StageSession {
    /// Frames asked for at a time: often enough to show progress and to stop between.
    static let batch = 30
    static let videoSize = (width: 3840, height: 2160)

    private let browser: any StageBrowsing
    private let folder: URL

    static func opening(_ browser: any StageBrowsing, folder: URL, preview: URL? = nil) async throws -> StageSession {
        guard let start = URL(string: Pages.url("start")) else { throw BrowserHostError.unavailable }
        _ = try await browser.launch(BrowserLaunch(
            profileDirectory: folder.appendingPathComponent("profile", isDirectory: true), startURL: start,
            window: SceneScript.window, allowedOrigins: [Pages.origin], scale: 1, pagesDirectory: folder, preview: preview))
        return StageSession(browser: browser, folder: folder)
    }

    private init(browser: any StageBrowsing, folder: URL) {
        self.browser = browser
        self.folder = folder
    }

    /// Loads the scene written in the folder.
    func open<Answer: Decodable>(_ type: Answer.Type) async throws -> Answer {
        let found = try await call("open")
        return try JSONDecoder().decode(Answer.self, from: Data((found.answer ?? "{}").utf8))
    }

    /// Moments of the scene side by side, as one JPEG.
    func sheet(times: [Double]) async throws -> Data {
        let output = folder.appendingPathComponent("sheet.jpg")
        try await call("sheet", options: ["times": .array(times.map { .double($0) })], output: output)
        return try Data(contentsOf: output)
    }

    /// Draws every frame and encodes it, into a movie at `url`.
    func film(_ report: StageReport, to url: URL, progress: (Double) -> Void) async throws {
        let encoded = folder.appendingPathComponent("frames.h264")
        try? FileManager.default.removeItem(at: encoded)
        let size = Self.videoSize
        for from in stride(from: 0, to: report.frames, by: Self.batch) {
            try Task.checkCancellation()
            try await call("encode", options: [
                "from": .int(from), "count": .int(min(Self.batch, report.frames - from)),
                "width": .int(size.width), "height": .int(size.height),
            ], output: encoded)
            progress(Double(min(from + Self.batch, report.frames)) / Double(report.frames))
        }
        try await EncodedMovie.write(
            samples: encoded, configuration: encoded.appendingPathExtension("avcc"),
            width: size.width, height: size.height, fps: report.fps, to: url)
    }

    func close() async { await browser.close() }

    @discardableResult
    private func call(_ name: String, options: JSONValue = [:], output: URL? = nil) async throws -> StageAnswer {
        let answer = try await browser.scene(name, options: options, output: output)
        if let problem = answer.problem { throw StoryboardError.invalid(problem) }
        return answer
    }
}
