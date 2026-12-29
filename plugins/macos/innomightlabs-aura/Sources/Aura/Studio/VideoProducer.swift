import Combine
import CoreGraphics
import Foundation

enum ProductionError: Error, LocalizedError {
    case take(String, step: Int?)
    case stopped
    case screenLocked

    var errorDescription: String? {
        switch self {
        case .take(let reason, let step):
            step.map { "Step \($0) failed: \(reason) Look at the page, fix the step, and record again." } ?? reason
        case .stopped: "The recording was stopped."
        case .screenLocked: "The Mac's screen is locked or asleep, so nothing can be filmed. Ask the person to unlock it, then record again."
        }
    }
}

/// Something only the person can do while the agent works.
enum PersonRequest: Identifiable {
    case signIn(host: String, submit: (Credential) -> Void)
    case takeOver(reason: String, resume: () -> Void)

    var id: String {
        switch self {
        case .signIn(let host, _): "sign-in \(host)"
        case .takeOver(let reason, _): "take-over \(reason)"
        }
    }
}

struct FinishedVideo: Sendable {
    let file: URL
    let take: String
    let steps: Int
}

/// Turns a storyboard into a video: narration spoken first, then a rehearsal and the take, then
/// the editor's render with its zooms, cursor and captions.
@MainActor
struct VideoProducer {
    let engine: BrowserEngineInstaller
    let recorder: RecordingController
    let vault: any CredentialStoring
    var voice: @MainActor () throws -> NarrationVoice.Resolved = { try NarrationVoice.resolve() }
    var isScreenLocked: @MainActor () -> Bool = {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
            || CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    func record(
        _ spec: DemoSpec, profile: URL, narrationCache: URL, output: URL,
        ask: @escaping (PersonRequest?) -> Void, status: @escaping (String) -> Void
    ) async throws -> FinishedVideo {
        guard !isScreenLocked() else { throw ProductionError.screenLocked }
        status("Preparing the narration")
        let narration = try await narration(for: spec, cache: narrationCache)

        status("Rehearsing")
        let replay = ReplayEngine(browser: try engine.browser(), recordingController: recorder, vault: vault)
        try replay.start(spec: spec, profileDirectory: profile, options: ReplayOptions(narration: narration))
        defer { ask(nil) }
        var asked: String?
        while replay.isRunning {
            if Task.isCancelled {
                await replay.stop()
                throw ProductionError.stopped
            }
            let request = request(from: replay)
            if request?.id != asked {
                asked = request?.id
                ask(request)
            }
            status(describe(replay.state))
            try? await Task.sleep(for: .milliseconds(200))
        }
        let failed = spec.steps.firstIndex { $0.id == replay.failedStepID }.map { $0 + 1 }
        if case .failed = replay.state {
            throw ProductionError.take(replay.lastError ?? "The recording failed.", step: failed)
        }
        guard replay.state == .finished, let folder = replay.sessionFolder else { throw ProductionError.stopped }

        status("Rendering the video")
        let review = ReviewViewModel(folder: folder)
        defer { review.close() }
        await review.load()
        try await TakeEditor.opened(review).render(to: output)
        return FinishedVideo(file: output, take: folder.id, steps: spec.steps.count)
    }

    private func narration(for spec: DemoSpec, cache: URL) async throws -> NarrationTrack? {
        let items = NarrationPlan.items(for: spec)
        guard !items.isEmpty else { return nil }
        let voice = try voice()
        return try await NarrationRenderer.render(
            items, voice: voice.sample, voiceID: voice.cacheID, using: voice.synthesizer, cacheDirectory: cache
        )
    }

    private func request(from replay: ReplayEngine) -> PersonRequest? {
        switch replay.state {
        case .needsCredential(let request):
            .signIn(host: request.host) { replay.provide($0) }
        case .userControl:
            .takeOver(reason: replay.signInNote ?? "Finish this step in the browser, then continue.") { replay.resume() }
        default:
            nil
        }
    }

    private func describe(_ state: ReplayState) -> String {
        switch state {
        case .launching, .calibrating: "Opening the browser"
        case .rehearsing: "Rehearsing"
        case .recording: "Recording"
        case .userControl, .needsCredential: "Waiting for you"
        case .stopping: "Saving the take"
        default: "Preparing"
        }
    }
}

extension BrowserEngineInstaller {
    /// A browser driven by the installed engine.
    func browser() throws -> PlaywrightBrowserHost {
        guard isReady, let script = Bundle.main.url(forResource: "aura-browser-host", withExtension: "mjs") else {
            throw BrowserHostError.unavailable
        }
        return PlaywrightBrowserHost(
            nodeURL: nodeURL, scriptURL: script, workingDirectory: workingDirectory, browserURL: chromiumURL
        )
    }
}
