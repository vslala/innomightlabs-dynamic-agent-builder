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

    /// The recording as an agent reads it: timing, narration lines, zooms and their ids.
    func digest() throws -> SessionDigest {
        guard let digest = review.buildDigest(demoLimit: .max) else { throw TakeError.unreadable("it has no timeline") }
        return digest
    }

    /// - Parameter operations: a JSON array of edit operations.
    /// - Returns: what was not applied, and why.
    func apply(_ operations: String, count: Int) async throws -> [String] {
        let parsed = EditSuggestionParser.parse(operations).suggestions.map(\.operation)
        guard !parsed.isEmpty else { throw TakeError.noEdits }
        var problems = try await apply(parsed)
        if parsed.count < count {
            problems.insert("\(count - parsed.count) operation(s) had an unknown shape and were skipped.", at: 0)
        }
        return problems
    }

    /// Makes the edits, speaking any new words first. They undo as one step.
    /// - Returns: what was not applied, and why.
    func apply(_ operations: [EditOperation]) async throws -> [String] {
        let depth = review.store?.undoDepth ?? 0
        var problems: [String] = []
        for operation in operations {
            if case .setNarration(let line) = operation {
                if try await !review.renderNarration(line) {
                    problems.append("A narration line was refused: it overlaps another.")
                }
            } else if case .setEffect(let effect) = operation {
                do {
                    if try !review.setEffect(effect) {
                        problems.append("The sound effect was refused: "
                                        + (review.store?.lastError?.localizedDescription ?? "it could not be placed."))
                    }
                } catch {
                    problems.append(error.localizedDescription)
                }
            } else if case .replaceSpeech(let replacement) = operation {
                if try await !review.renderReplacement(replacement) {
                    problems.append("The new speech was refused: "
                                    + (review.store?.lastError?.localizedDescription ?? "it could not be placed."))
                }
            } else if !review.apply(operation) {
                problems.append("Refused: \(EditOperationDescription.summary(operation))")
            }
        }
        review.store?.joinUndoSteps(since: depth)
        review.store?.flush()
        return problems
    }
}

/// The recordings open anywhere in the app. There is exactly one editor per recording, shared by
/// the studio and the agent: two would overwrite each other's edits.
@MainActor
final class TakeLibrary {
    private struct Open {
        let review: ReviewViewModel
        let loading: Task<Void, any Error>
    }

    /// A recording's narration, as it was opened or has just been edited.
    typealias Spoken = (session: String, narration: [NarrationLine])
    let opened = PassthroughSubject<Spoken, Never>()
    let edited = PassthroughSubject<Spoken, Never>()

    let directory: URL
    let speech: SpeechEngineHub
    private let wordTimer: (any WordTimer)?
    /// The person's sounds and Aura's, shared by every recording.
    let sounds: SoundLibrary
    /// The characters, motions and sets of animated scenes, shared the same way.
    let assets: AssetLibrary
    private var open: [String: Open] = [:]
    private var watching: [String: AnyCancellable] = [:]
    private var claims: [ObjectIdentifier: () -> Set<String>] = [:]

    init(speech: SpeechEngineHub, directory: URL = SessionFolder.defaultBaseDirectory, wordTimer: (any WordTimer)? = nil) {
        sounds = SoundLibrary(folder: directory.appendingPathComponent("Sounds", isDirectory: true))
        assets = AssetLibrary(folder: directory.appendingPathComponent("Library", isDirectory: true))
        self.wordTimer = wordTimer
        self.speech = speech
        self.directory = directory
    }

    /// The editor for a recording, loading in the background on first use.
    func review(_ session: String) -> ReviewViewModel? {
        (try? entry(SessionFolder.recorded(session, in: directory)))?.review
    }

    func review(of folder: SessionFolder) -> ReviewViewModel {
        entry(folder).review
    }

    /// The editor for a recording, only if something already opened it.
    func existing(_ session: String) -> ReviewViewModel? { open[session]?.review }

    var loaded: [ReviewViewModel] { open.values.map(\.review) }

    func editor(_ session: String) async throws -> TakeEditor {
        let entry = entry(try SessionFolder.recorded(session, in: directory))
        try await entry.loading.value
        // It may have been unloaded to take new files since.
        await entry.review.load()
        return try await TakeEditor.opened(entry.review)
    }

    /// An open project keeps its recordings open, whatever windows come and go.
    func claim(for owner: AnyObject, _ sessions: @escaping () -> Set<String>) {
        claims[ObjectIdentifier(owner)] = sessions
    }

    /// The owner is done with its recordings.
    func unclaim(_ owner: AnyObject) {
        let sessions = claims.removeValue(forKey: ObjectIdentifier(owner))?() ?? []
        sessions.forEach(release)
    }

    /// Saves and lets go of a recording no open project needs.
    func release(_ session: String) {
        guard !claims.values.contains(where: { $0().contains(session) }) else {
            open[session]?.review.pause()
            open[session]?.review.store?.flush()
            return
        }
        discard(session)
    }

    /// Lets go of a recording, whoever has it: it is about to be deleted.
    func discard(_ session: String) {
        watching[session] = nil
        guard let entry = open.removeValue(forKey: session) else { return }
        entry.loading.cancel()
        entry.review.close()
    }

    /// Saves every edit, as the app quits.
    func flush() {
        for entry in open.values { entry.review.store?.flush() }
    }

    private func entry(_ folder: SessionFolder) -> Open {
        let session = folder.id
        if let existing = open[session] { return existing }
        let review = ReviewViewModel(folder: folder, speech: speech, wordTimer: wordTimer, sounds: sounds)
        // A reload brings a new store, so its document is followed through the model.
        watching[session] = review.$store
            .compactMap { $0 }
            .map { $0.$document.dropFirst() }
            .switchToLatest()
            .removeDuplicates()
            .sink { [weak self] in self?.edited.send((session, $0.narration)) }
        let loading = Task { [weak self] in
            await review.load()
            _ = try await TakeEditor.opened(review)
            self?.opened.send((session, review.store?.document.narration ?? []))
        }
        let entry = Open(review: review, loading: loading)
        open[session] = entry
        return entry
    }
}

extension SessionFolder {
    /// A recording, by its folder name.
    static func recorded(_ id: String, in directory: URL = defaultBaseDirectory) throws -> SessionFolder {
        guard let folder = existingSessions(in: directory).first(where: { $0.id == id }) else {
            throw TakeError.unreadable("the recording \(id) is no longer in Movies/Aura")
        }
        return folder
    }
}
