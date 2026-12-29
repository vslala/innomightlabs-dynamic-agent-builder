import Combine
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

/// Renders and edits a loaded take through the same view model the editor uses, so what the agent
/// does is what the person sees there.
@MainActor
struct TakeEditor {
    let review: ReviewViewModel

    /// Waits for what an edit or render needs, once `load` has run.
    static func opened(_ review: ReviewViewModel) async throws -> TakeEditor {
        if case .failed(let reason) = review.state { throw TakeError.unreadable(reason) }
        // Captions come from the transcript, which loads after the rest.
        for _ in 0..<100 where review.transcript == nil
            && FileManager.default.fileExists(atPath: review.folder.transcriptURL.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        return TakeEditor(review: review)
    }

    func render(to output: URL) async throws {
        // The export is of the built preview, so it must have caught up with the latest edits.
        await review.settle()
        while case .running = review.exportState { try await Task.sleep(for: .milliseconds(200)) }
        guard review.timeline != nil else { throw TakeError.unreadable("it has no timeline") }
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: output)
        review.export(to: output)
        while true {
            switch review.exportState {
            case .finished: return
            case .failed(let reason): throw TakeError.export(reason)
            case .idle: throw TakeError.export("it was cancelled")
            case .running: try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// The recording as the editor's agent sees it: timing, narration lines, zooms and their ids.
    func digest() throws -> SessionDigest {
        guard let digest = review.buildDigest() else { throw TakeError.unreadable("it has no timeline") }
        return digest
    }

    /// - Parameter operations: a JSON array of edit operations.
    /// - Returns: what was not applied, and why.
    func apply(_ operations: String, count: Int) async throws -> [String] {
        let suggestions = EditSuggestionParser.parse(operations).suggestions
        guard !suggestions.isEmpty else { throw TakeError.noEdits }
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
}

/// The open recordings behind a project's scenes. There is exactly one editor per recording, shared
/// by the timeline on screen and the agent: two would overwrite each other's edits.
@MainActor
final class TakeLibrary {
    private struct Open {
        let review: ReviewViewModel
        let loading: Task<Void, any Error>
    }

    /// A recording was opened, or its edits changed: what is now said in it.
    var onOpen: (String, [NarrationLine]) -> Void = { _, _ in }
    var onEdit: (String, [NarrationLine]) -> Void = { _, _ in }

    private let speech: SpeechEngineHub
    private var open: [String: Open] = [:]
    private var watching: [String: AnyCancellable] = [:]

    init(speech: SpeechEngineHub) {
        self.speech = speech
    }

    /// The editor for a recording, loading in the background on first use.
    func review(_ session: String) -> ReviewViewModel? {
        (try? entry(session))?.review
    }

    var loaded: [ReviewViewModel] { open.values.map(\.review) }

    func editor(_ session: String) async throws -> TakeEditor {
        let entry = try entry(session)
        try await entry.loading.value
        return TakeEditor(review: entry.review)
    }

    /// Saves every edit and lets the players go.
    func close() {
        watching = [:]
        for entry in open.values {
            entry.loading.cancel()
            entry.review.close()
        }
        open = [:]
    }

    private func entry(_ session: String) throws -> Open {
        if let existing = open[session] { return existing }
        let review = ReviewViewModel(folder: try SessionFolder.recorded(session), speech: speech)
        let loading = Task { [weak self] in
            await review.load()
            _ = try await TakeEditor.opened(review)
            self?.onOpen(session, review.store?.document.narration ?? [])
            self?.watching[session] = review.store?.$document
                .dropFirst()
                .removeDuplicates()
                .sink { [weak self] in self?.onEdit(session, $0.narration) }
        }
        let entry = Open(review: review, loading: loading)
        open[session] = entry
        return entry
    }
}
