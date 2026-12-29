import Foundation

enum TakeError: Error, LocalizedError {
    case unreadable(String)
    case export(String)
    case noEdits

    var errorDescription: String? {
        switch self {
        case .unreadable(let reason): "The recording could not be opened: \(reason)"
        case .export(let reason): "The video could not be exported: \(reason)"
        case .noEdits: "None of those are edit operations. See the video_edit description for their shapes."
        }
    }
}

/// Renders and edits a finished take without opening its window, through the same view model the
/// editor uses, so what the agent does is what the person would see there.
@MainActor
struct TakeEditor {
    let folder: SessionFolder

    func render(to output: URL) async throws {
        let review = try await open()
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: output)
        review.export(to: output)
        while true {
            switch review.exportState {
            case .finished: return
            case .failed(let reason): throw TakeError.export(reason)
            default: try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// The recording as the editor's agent sees it: timing, narration lines, zooms and their ids.
    func digest() async throws -> SessionDigest {
        guard let digest = try await open().buildDigest() else {
            throw TakeError.unreadable("it has no timeline")
        }
        return digest
    }

    /// - Parameter operations: a JSON array of edit operations.
    /// - Returns: what was not applied, and why.
    func apply(_ operations: String, count: Int) async throws -> [String] {
        let suggestions = EditSuggestionParser.parse(operations).suggestions
        guard !suggestions.isEmpty else { throw TakeError.noEdits }
        let review = try await open()
        var problems: [String] = []
        if suggestions.count < count {
            problems.append("\(count - suggestions.count) operation(s) had an unknown shape and were skipped.")
        }
        for suggestion in suggestions {
            if case .setNarration(let line) = suggestion.operation {
                if try await !review.renderNarration(line) {
                    problems.append("A narration line was refused: it overlaps another.")
                }
            } else if !review.apply(suggestion.operation) {
                problems.append("Refused: \(suggestion.operation)")
            }
        }
        review.store?.flush()
        return problems
    }

    private func open() async throws -> ReviewViewModel {
        let review = ReviewViewModel(folder: folder)
        await review.load()
        if case .failed(let reason) = review.state { throw TakeError.unreadable(reason) }
        // Captions come from the transcript, which loads after the rest.
        for _ in 0..<100 where review.transcript == nil && FileManager.default.fileExists(atPath: folder.transcriptURL.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        return review
    }
}
