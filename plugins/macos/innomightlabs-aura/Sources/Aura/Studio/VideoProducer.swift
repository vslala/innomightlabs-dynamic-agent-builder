import Combine
import Foundation

enum ProductionError: Error, LocalizedError {
    case take(String, step: Int?)
    case stopped

    var errorDescription: String? {
        switch self {
        case .take(let reason, let step):
            step.map { "Step \($0) failed: \(reason) Look at the page, fix the step, and record again." } ?? reason
        case .stopped: "The recording was stopped."
        }
    }
}

/// Something only the person can do while the agent works.
enum PersonRequest: Identifiable {
    case signIn(SignInForm, answer: (SignInAnswer) -> Void)
    /// The browser is the person's, to do what only they can.
    case takeOver(HandOver)
    /// A one-time code the page is asking for.
    case code(CodeForm, answer: (CodeAnswer) -> Void)
    /// A click that spends money or destroys something.
    case approve(action: String, site: String, answer: (ClickAnswer) -> Void)

    var id: String {
        switch self {
        case .signIn(let form, _): "sign-in \(form.host)"
        case .code(let form, _): "code \(form.host)"
        case .takeOver(let handOver): "take-over \(handOver.reason)"
        case .approve(let action, let site, _): "approve \(action) \(site)"
        }
    }
}

/// The person has the browser until they give it back.
struct HandOver {
    let reason: String
    /// The page as they use it inside Aura.
    let screen: BrowserScreen
    /// Set when the browser has a window that can be brought out, for what only shows there.
    var windowName: String? = nil
    var showWindow: () -> Void = {}
    let resume: () -> Void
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

    func record(
        _ spec: DemoSpec, profile: URL, pages: URL, preview: URL? = nil, narrationCache: URL, output: URL,
        ask: @escaping (PersonRequest?) -> Void, status: @escaping (String) -> Void
    ) async throws -> FinishedVideo {
        status("Preparing the narration")
        let narration = try await narration(for: spec, cache: narrationCache)

        status("Rehearsing")
        // Aura's own pages need nothing of theirs, so only websites are filmed in their browser.
        let personal = (try? DemoSpec.origin(of: spec.startURL)) == Pages.origin ? nil : WebBrowser.current
        let used = personal?.profile ?? profile
        let lease = try await ProfileLeases.shared.claim(used)
        defer { ProfileLeases.shared.release(used, lease) }
        let replay = ReplayEngine(browser: try engine.browser(for: personal), recordingController: recorder, vault: vault)
        try replay.start(spec: spec, profileDirectory: used,
                         options: ReplayOptions(narration: narration, pagesDirectory: pages, preview: preview))
        defer {
            ask(nil)
            if let preview { LiveBrowser.forget(preview) }
        }
        var asked: String?
        var byHand = false
        while replay.isRunning {
            if Task.isCancelled {
                await replay.stop()
                throw ProductionError.stopped
            }
            let request = request(from: replay) {
                byHand = true
                Task { await replay.stop() }
            }
            if request?.id != asked {
                asked = request?.id
                ask(request)
            }
            status(describe(replay.state))
            try? await Task.sleep(for: .milliseconds(200))
        }
        if byHand { throw ProductionError.take(ReplayError.signInNeedsPerson.localizedDescription, step: nil) }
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

    private func request(from replay: ReplayEngine, giveUp: @escaping () -> Void) -> PersonRequest? {
        guard case .needsCredential(let request) = replay.state else { return nil }
        return .signIn(SignInForm(host: request.host, fields: request.fields)) { answer in
            if case .filled(let credential) = answer { replay.provide(credential) } else { giveUp() }
        }
    }

    private func describe(_ state: ReplayState) -> String {
        switch state {
        case .launching: "Opening the browser"
        case .rehearsing: "Rehearsing"
        case .recording: "Recording"
        case .needsCredential: "Waiting for you"
        case .stopping: "Saving the take"
        default: "Preparing"
        }
    }
}

extension BrowserEngineInstaller {
    /// The engine's test browser, which draws animated scenes and Aura's own pages.
    func browser() throws -> PlaywrightBrowserHost { try browser(for: nil) }

    /// A browser driven by the installed engine: the person's chosen one for websites, or the test one.
    func browser(for choice: WebBrowser?) throws -> PlaywrightBrowserHost {
        guard isReady, let script = Bundle.main.url(forResource: "aura-browser-host", withExtension: "mjs") else {
            throw BrowserHostError.unavailable
        }
        return PlaywrightBrowserHost(
            nodeURL: nodeURL, scriptURL: script, workingDirectory: workingDirectory,
            browserURL: choice?.executable ?? chromiumURL,
            personalExtension: try choice.map { _ in try BrowserExtension.bundled() }
        )
    }
}
