import Combine
import Foundation

/// How a take's picture reaches the recorder. Tests need neither Chrome nor video.
@MainActor
protocol ReplayCapturePreparing {
    /// Starts the browser's picture flowing and says how to record it.
    func prepare(browser: any BrowserDriving, window: WindowSize) async throws -> ReplayCapture
}

struct ReplayCapture {
    var request: RecordingRequest
    var viewport: BrowserViewportMetadata
}

/// Capture hardware and its session clock are the only recording dependencies of replay.
@MainActor
protocol BrowserTakeRecording: AnyObject {
    var state: RecordingState { get }
    var currentSessionFolder: SessionFolder? { get }
    func startBrowserTake(_ request: RecordingRequest, spec: DemoSpec, viewport: BrowserViewportMetadata) async throws -> SessionFolder
    func currentSessionTime() -> TimeInterval?
    func browserStep(label: String)
    func pause()
    func resume()
    func prepareToStopBrowserTake(sessionID: String)
    func stopBrowserTake(sessionID: String, status: BrowserTakeMetadata.Status, failureReason: String?) async throws
}

struct ReplayOptions: Equatable, Sendable {
    var pacing = ActionPacing()
    /// Lines spoken before the take. When present the take is paced to them: each step waits for
    /// its own line to finish, so voice and picture cannot drift apart.
    var narration: NarrationTrack? = nil
    var pagesDirectory: URL? = nil
    var preview: URL? = nil
    var sounds = SoundLibrary()
}

enum ReplayPhase: String, Equatable, Sendable { case rehearsal, take }

/// A login form with nothing saved for its host: the person is asked, and what they give is
/// saved only if it signs in.
struct SignInRequest: Equatable, Sendable {
    var phase: ReplayPhase
    var stepID: String
    var host: String
    var fields: [SignInField] = [.username, .password]
}

enum ReplayState: Equatable, Sendable {
    case idle, launching
    case rehearsing(stepID: String)
    case preparingTake
    case needsCredential(SignInRequest)
    case recording(stepID: String?)
    case stopping, finished, stopped
    case failed(reason: String)
}

enum ReplayError: Error, LocalizedError {
    case busy, recorderBusy, expectationFailed, recordingInterrupted, invalidProfile, persistenceFailed
    case signInFailed(forgotten: Bool)
    case signInNeedsPerson
    case noBrowserSound
    var errorDescription: String? {
        switch self {
        case .busy: "A browser replay is already running."
        case .recorderBusy: "Stop the current recording before starting a browser take."
        case .expectationFailed: "The browser step did not reach its expected result. Repair the spec before trying again."
        case .recordingInterrupted: "The browser recording was interrupted. Any partial session has been retained."
        case .invalidProfile: "Choose a local browser profile directory. Sign-ins are saved in the Keychain, never in a spec."
        case .persistenceFailed: "The browser take's session data could not be saved. Any partial session has been retained."
        case .noBrowserSound:
            "The page's sound could not be captured: the browser opened no audio. Record without sound, or try again."
        case .signInNeedsPerson:
            "This sign-in needs the person. Open the sign-in page with browser_open, use browser_hand_over so they "
                + "can finish it, then record again."
        case .signInFailed(let forgotten):
            "The sign-in did not work\(forgotten ? ", so the saved one was forgotten" : ""). Ask the person to check it, "
                + "then sign in with browser_open and browser_sign_in before recording again."
        }
    }
}

/// Only fixed local descriptions and exact machine-code matches may reach replay diagnostics.
/// Associated strings and arbitrary underlying errors can contain page content or credentials.
func replayFailureDescription(_ error: any Error) -> String {
    switch error {
    case ReplayError.recordingInterrupted:
        return "The browser recording was interrupted."
    case ReplayError.persistenceFailed:
        return "The browser take's session data could not be saved."
    case let error as ReplayError:
        return error.localizedDescription
    case is DemoSpecError:
        return "The demo spec is invalid. Check its actions, parameters and allowed origins before trying again."
    case BrowserHostError.refused(let code):
        switch code {
        case "elementNotFound":
            return "The target element was not found (elementNotFound). Check the step's locator and that the page is ready."
        case "drawingNotFound":
            return "A part named in the scene is not on the page (drawingNotFound). Use the ids draw_diagram or draw_board returned."
        case "scrollPositionNotReached":
            return "The page has nothing to scroll (scrollPositionNotReached). Remove the scroll, or scroll the element that scrolls."
        case "ambiguousLocator":
            return "More than one element matches the locator (ambiguousLocator). Make the step's locator more specific."
        case "sensitiveInput":
            return "Aura refused a sensitive input (sensitiveInput). Credentials are entered only by a sign_in step."
        case "originRefused":
            return "Navigation was refused (originRefused). The take may only visit sites explored beforehand."
        case "invalidLocator":
            return "The locator is invalid (invalidLocator). Repair the step's locator before trying again."
        case "signInFormNotFound":
            return "No sign-in form was found (signInFormNotFound). Check the step before signing in."
        case "signInHostChanged":
            return "The sign-in page moved to another site before Aura could fill it (signInHostChanged). Nothing was typed there."
        case "framesUnsupported":
            return "Frame targets are unsupported (framesUnsupported). Choose an element in the main page."
        default:
            // Only the host's own codes, which are words; anything else could carry page content.
            let isCode = !code.isEmpty && code.count <= 64 && code.allSatisfy { $0.isASCII && $0.isLetter }
            return "The browser refused the command\(isCode ? " (\(code))" : ""). Check the step and try again."
        }
    case let error as BrowserHostError:
        return error.localizedDescription
    default:
        return "Browser replay failed. Check the spec and try again."
    }
}

/// No UI or review-window ownership. App supplies its shared recording controller and owns
/// this engine's window. A successful rehearsal is mandatory for every start, including retakes.
@MainActor
final class ReplayEngine: ObservableObject {
    @Published private(set) var state: ReplayState = .idle
    @Published private(set) var sessionFolder: SessionFolder?
    @Published private(set) var lastError: String?
    @Published private(set) var failedStepID: String?
    var isRunning: Bool { runTask != nil }

    private let browser: any BrowserDriving
    private let recorder: any BrowserTakeRecording
    private let capture: any ReplayCapturePreparing
    private let vault: any CredentialStoring
    private var providedCredential: Credential?
    private var runTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var recorderMonitor: Task<Void, Never>?
    private var interruptionTask: Task<Void, Never>?
    private var expectedRecorderState: RecordingState = .recording
    private var log: ActionLogWriter?
    private var currentStepID: String?
    private var takeStarted = false
    private var failureReason: String?
    private var narrationLines: [NarrationLine] = []
    private var effects: [SoundEffect] = []
    /// Takes the browser's sound, keeping it off the speakers, for as long as the browser is up.
    private var soundTap: ProcessAudioTap?

    init(browser: any BrowserDriving, recordingController: RecordingController,
         vault: any CredentialStoring = KeychainCredentialStore()) {
        self.browser = browser
        recorder = recordingController
        capture = FrameReplayCapture()
        self.vault = vault
    }

    init(browser: any BrowserDriving, recorder: any BrowserTakeRecording, capture: any ReplayCapturePreparing,
         vault: any CredentialStoring = KeychainCredentialStore()) {
        self.browser = browser; self.recorder = recorder; self.capture = capture; self.vault = vault
    }

    /// The username and password asked for, when nothing was saved.
    func provide(_ credential: Credential) {
        guard case .needsCredential = state else { return }
        providedCredential = credential
    }

    /// Returns immediately; observe `state`. The caller has explicitly approved rehearsal's
    /// real side effects. No credentials are accepted, fetched or stored by this API.
    func start(spec: DemoSpec, profileDirectory: URL, options: ReplayOptions = ReplayOptions()) throws {
        guard runTask == nil else { throw ReplayError.busy }
        guard recorder.state == .idle else { throw ReplayError.recorderBusy }
        try spec.validate()
        guard profileDirectory.isFileURL else { throw ReplayError.invalidProfile }
        guard options.pacing.moveSeconds.isFinite, (0...10).contains(options.pacing.moveSeconds),
              (1...240).contains(options.pacing.steps), (0...1000).contains(options.pacing.typeDelayMs) else {
            throw DemoSpecError.invalid("Invalid replay pacing")
        }
        sessionFolder = nil; lastError = nil; failedStepID = nil; failureReason = nil
        takeStarted = false; currentStepID = nil
        narrationLines = []
        effects = []
        providedCredential = nil
        state = .launching
        runTask = Task { await self.run(spec: spec, profileDirectory: profileDirectory, options: options) }
    }

    /// Safe in every state, including launch, rehearsal, sign-in and start-up.
    /// Closing the host also interrupts a command that is waiting on the page.
    func stop() async {
        guard let task = runTask else { return }
        // Finalization already owns teardown. In particular, Stop must not close Chrome
        // underneath a successful take whose capture stream is still being retired.
        if state == .stopping {
            await task.value
            return
        }
        if takeStarted, ownsRecording, let folder = sessionFolder {
            expectedRecorderState = .paused
            recorder.prepareToStopBrowserTake(sessionID: folder.id)
        }
        state = .stopping
        task.cancel()
        await browser.close()
        await task.value
    }

    func waitUntilFinished() async { await runTask?.value }

    deinit { eventTask?.cancel() }

    private func run(spec: DemoSpec, profileDirectory: URL, options: ReplayOptions) async {
        // Cancelling an AsyncStream iterator terminates the host's stream permanently. Keep
        // one weak observer for this engine's lifetime so a retake still receives safety events.
        if eventTask == nil {
            eventTask = Task { [weak self, browser] in
                for await event in browser.events {
                    guard !Task.isCancelled else { break }
                    self?.receive(event)
                }
            }
        }
        var terminal: ReplayState = .finished
        do {
            try Task.checkCancellation()
            let launched = try await browser.launch(BrowserLaunch(profileDirectory: profileDirectory,
                startURL: spec.startURL, window: spec.window, allowedOrigins: spec.allowedOrigins,
                scale: FrameReplayCapture.scale, pagesDirectory: options.pagesDirectory, preview: options.preview,
                sound: spec.sound == true))
            try Task.checkCancellation()
            let firstRecordedStep = spec.steps.prefix { $0.action.isSignIn }.count
            try await signOut(for: spec)
            try await prepareStart(spec: spec, phase: .rehearsal, options: options, leadingCount: firstRecordedStep)
            // Taken before anything is rehearsed, so nothing is heard while it works.
            if spec.sound == true { soundTap = try await tapSound(of: launched.chromeProcessID) }
            for step in spec.steps.dropFirst(firstRecordedStep) {
                try Task.checkCancellation()
                state = .rehearsing(stepID: step.id)
                try await perform(step, spec: spec, phase: .rehearsal, options: options)
            }

            state = .preparingTake
            try await signOut(for: spec)
            try await prepareStart(spec: spec, phase: .take, options: options, leadingCount: firstRecordedStep)
            try Task.checkCancellation()
            state = .preparingTake
            let prepared = try await capture.prepare(browser: browser, window: spec.window)
            var request = prepared.request
            request.hidesSystemCursor = true
            request.browserTake = BrowserTakeMetadata(specID: spec.id, revision: spec.revision)
            if let soundTap {
                request.browserSound = soundTap
                request.profile = RecordingProfile(tracks: request.profile.tracks.union([.systemAudio]))
            }
            takeStarted = true
            sessionFolder = try await recorder.startBrowserTake(request, spec: spec, viewport: prepared.viewport)
            try Task.checkCancellation()
            guard let sessionFolder else { throw ReplayError.recordingInterrupted }
            expectedRecorderState = .recording
            startRecorderMonitor()
            log = try ActionLogWriter(folder: sessionFolder)
            state = .recording(stepID: nil)
            try await browser.play()
            try await speakEdge(.intro, options: options)
            for step in spec.steps.dropFirst(firstRecordedStep) {
                try Task.checkCancellation()
                guard ownsRecording, recorder.state == .recording else { throw ReplayError.recordingInterrupted }
                state = .recording(stepID: step.id)
                try await perform(step, spec: spec, phase: .take, options: options)
            }
            try await speakEdge(.outro, options: options)
            try Task.checkCancellation()
            guard ownsRecording, recorder.state == .recording else { throw ReplayError.recordingInterrupted }
        } catch {
            let failedPhase = failurePhase
            if failureReason != nil || (!Task.isCancelled && !(error is CancellationError)) {
                switch state {
                case .rehearsing(let id): failedStepID = id
                case .recording(let id): failedStepID = id
                case .needsCredential(let request): failedStepID = request.stepID
                default: failedStepID = currentStepID
                }
            }
            if let failureReason {
                terminal = .failed(reason: failureReason)
                lastError = "\(failedPhase): \(message(for: failureReason))"
            } else if Task.isCancelled || error is CancellationError {
                terminal = .stopped
            } else {
                let reason = error is ReplayError ? "replayFailed" : "browserFailed"
                terminal = .failed(reason: reason)
                lastError = "\(failedPhase): \(replayFailureDescription(error))\(partialTakeDescription)"
            }
        }
        let closeAfterRecording = terminal == .finished
        state = .stopping
        currentStepID = nil
        recorderMonitor?.cancel(); recorderMonitor = nil
        await interruptionTask?.value
        interruptionTask = nil
        // Failure/Stop must interrupt an in-flight command. A successful take has no
        // command to interrupt: its captured window must outlive media finalization.
        if !closeAfterRecording { await browser.close() }
        log?.close(); log = nil
        if takeStarted, let folder = sessionFolder, !effects.isEmpty {
            try? JSONEncoder().encode(effects).write(to: folder.effectListURL, options: .atomic)
        }
        if takeStarted, let folder = sessionFolder, !narrationLines.isEmpty {
            // Kept for partial takes too: a line already played is already in the picture's timeline.
            try? JSONEncoder().encode(narrationLines).write(to: folder.narrationLinesURL, options: .atomic)
            NarrationTranscript.build(narrationLines).write(to: folder.transcriptURL)
        }
        if takeStarted, let folder = sessionFolder {
            let status: BrowserTakeMetadata.Status
            switch terminal {
            case .finished: status = .finished
            case .stopped: status = .stopped
            default: status = .failed
            }
            do {
                try await recorder.stopBrowserTake(sessionID: folder.id, status: status, failureReason: status == .failed ? (failureReason ?? "replayFailed") : nil)
                // Ordinary App controls may already have finalized this folder. Preserve its
                // media, but do not label an interrupted replay as a successful manual stop.
                if status == .failed, var manifest = RecordingManifest.load(from: folder.manifestURL),
                   manifest.browserTake != nil, manifest.browserTake?.status != .failed {
                    manifest.browserTake?.status = .failed
                    manifest.browserTake?.failureReason = failureReason ?? "replayFailed"
                    try manifest.write(to: folder.manifestURL)
                }
                if status != .failed, let folder = sessionFolder,
                   RecordingManifest.load(from: folder.manifestURL)?.browserTake?.status == .failed {
                    terminal = .failed(reason: "recordingFailed")
                    lastError = "Finalizing recording: \(message(for: "recordingFailed"))"
                }
            } catch {
                terminal = .failed(reason: "persistenceFailed")
                lastError = "Finalizing recording: \(message(for: "persistenceFailed"))"
            }
        }
        if closeAfterRecording { await browser.close() }
        // Only once the browser is gone, or its sound would return to the speakers.
        soundTap?.close()
        soundTap = nil
        takeStarted = false
        state = terminal
        runTask = nil
    }

    private var ownsRecording: Bool {
        guard let sessionFolder else { return false }
        return recorder.currentSessionFolder?.id == sessionFolder.id
    }

    /// A spec that shows signing in starts signed out, both rehearsing and recording, so what was
    /// rehearsed is what gets filmed. One that only needs to be signed in, its sign-in first and
    /// off camera, keeps the session and signs in only if it has lapsed.
    private func signOut(for spec: DemoSpec) async throws {
        let shown = spec.steps.drop { $0.action.isSignIn }.contains { $0.action.isSignIn }
        if shown { try await browser.clearSession() }
    }

    /// Opens the start page. Sign-ins that come first are made there (or wherever it redirects),
    /// and the take then begins from the start page.
    private func prepareStart(spec: DemoSpec, phase: ReplayPhase, options: ReplayOptions, leadingCount: Int) async throws {
        try Task.checkCancellation()
        _ = try await browser.perform(.goto(spec.startURL), pacing: .rehearsal)
        if leadingCount > 0 {
            for step in spec.steps.prefix(leadingCount) {
                try Task.checkCancellation()
                state = phase == .rehearsal ? .rehearsing(stepID: step.id) : .preparingTake
                try await perform(step, spec: spec, phase: phase, options: options)
            }
            _ = try await browser.perform(.goto(spec.startURL), pacing: .rehearsal)
        }
        let drawn = spec.steps.flatMap { step -> [String] in
            if case .draw(let ids, _) = step.action { ids } else { [] }
        }
        if !drawn.isEmpty { try await browser.stage(shown: spec.shown ?? [], drawn: drawn) }
    }

    private func startRecorderMonitor() {
        recorderMonitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.state != .stopping else { return }
                guard self.ownsRecording, self.recorder.state == self.expectedRecorderState else {
                    self.fail("recordingInterrupted")
                    return
                }
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { return }
            }
        }
    }

    private func perform(_ step: DemoStep, spec: DemoSpec, phase: ReplayPhase, options: ReplayOptions) async throws {
        if case .signIn(let doneWhen) = step.action {
            try await signIn(doneWhen: doneWhen, stepID: step.id, phase: phase)
            return
        }
        var line: PlayingLine?
        if phase == .take {
            currentStepID = step.id
            recorder.browserStep(label: step.intent)
            try append(.stepStart)
            line = try beginLine(.step(step.id), options: options, stepID: step.id)
            // The viewer hears what is about to happen, then sees it.
            if line != nil { try await wait(NarrationTiming.actionLead) }
        }
        var action = try step.action.resolved(parameters: spec.parameters)
        let drawingSounds = phase == .take && spec.drawingSounds == true
        if drawingSounds {
            if case .draw = step.action { try placeSound("pen", options: options) }
            if case .trace = step.action { try placeSound("whoosh", options: options) }
        }
        // A drawing lasts as long as what is said over it, so the two finish together.
        let spoken = line.map { $0.clip.duration - NarrationTiming.actionLead } ?? 1.4
        action = action.lasting(phase == .rehearsal ? 0 : min(20, max(0.8, spoken)))
        let outcome = try await browser.perform(action, pacing: phase == .rehearsal ? .rehearsal : options.pacing)
        try Task.checkCancellation()
        if drawingSounds, case .draw = step.action { try placeSound("pop", options: options) }
        if phase == .take, case .fill = step.action { try append(.typed) }
        if let expect = step.expect, !(try await browser.check(expect, timeout: 10)) {
            throw ReplayError.expectationFailed
        }
        if phase == .take {
            let rect = outcome.rect.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            try append(.stepEnd, rect: rect)
            try await finish(line, options: options)
            currentStepID = nil
        }
        try Task.checkCancellation()
    }

    // MARK: - Sound

    /// The browser's audio process shows up once its first page has opened an output.
    private func tapSound(of browser: Int32) async throws -> ProcessAudioTap {
        for _ in 0..<50 {
            let processes = ProcessAudioTap.audioProcesses(under: browser)
            if !processes.isEmpty { return try ProcessAudioTap(processes: processes) }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ReplayError.noBrowserSound
    }

    /// Places one of Aura's sounds at this moment of the take, as an ordinary effect to edit later.
    private func placeSound(_ name: String, options: ReplayOptions) throws {
        guard ownsRecording, let folder = sessionFolder, let at = recorder.currentSessionTime() else { return }
        effects.append(try options.sounds.make(SoundEffect(at: at, name: name, gain: 0.6), in: folder.effectsURL))
    }

    // MARK: - Signing in

    /// Signs in with the saved sign-in for the login form's host, asking for one if there is
    /// none. Nothing is filmed: a take is paused throughout.
    private func signIn(doneWhen: Expectation, stepID: String, phase: ReplayPhase) async throws {
        if try await browser.check(doneWhen, timeout: 3) { return }
        let wasRecording = takeStarted && ownsRecording && recorder.state == .recording
        if wasRecording {
            expectedRecorderState = .paused
            recorder.pause()
        }
        currentStepID = nil

        let form = try await browser.signInForm()
        let host = form.host
        guard !SignInPolicy.byHandOnly(host) else { throw ReplayError.signInNeedsPerson }
        var credential = form.needsSomethingNew ? nil : try vault.credential(for: host)
        let isNew = credential == nil
        if credential == nil {
            providedCredential = nil
            state = .needsCredential(SignInRequest(phase: phase, stepID: stepID, host: host, fields: form.fields))
            while providedCredential == nil { try await Task.sleep(for: .milliseconds(50)) }
            credential = providedCredential
            providedCredential = nil
        }
        try Task.checkCancellation()
        state = phase == .rehearsal ? .rehearsing(stepID: stepID) : .preparingTake
        guard let credential else { throw ReplayError.expectationFailed }
        try await browser.signIn(credential, host: host)

        if try await browser.check(doneWhen, timeout: 20) {
            if isNew { try vault.save(credential, for: host) }
        } else {
            // The form gone means the password was taken and something more is wanted, such as a
            // one-time code; only a form still asking means it was refused.
            guard (try? await browser.signInHost()) != nil else { throw ReplayError.signInNeedsPerson }
            // Tried once, never in a loop that could lock the account.
            if !isNew { try vault.forget(host: host) }
            throw ReplayError.signInFailed(forgotten: !isNew)
        }
        try Task.checkCancellation()
        if wasRecording {
            guard ownsRecording, recorder.state == .paused else { throw ReplayError.recordingInterrupted }
            expectedRecorderState = .recording
            recorder.resume()
            state = .recording(stepID: stepID)
        }
    }

    // MARK: - Narration

    /// A line that has started playing: when, and how long it runs.
    private struct PlayingLine {
        let clip: NarrationClip
        let startedAt: TimeInterval
    }

    /// Notes that a line starts now and puts its clip beside the session, where the editor
    /// looks for it. Nil when the take has no line for this slot.
    private func beginLine(_ slot: NarrationSlot, options: ReplayOptions, stepID: String?) throws -> PlayingLine? {
        guard let clip = options.narration?.clips[slot], ownsRecording, let folder = sessionFolder,
              let at = recorder.currentSessionTime() else { return nil }
        let line = NarrationLine(at: at, text: clip.text, duration: clip.duration, stepID: stepID)
        try FileManager.default.createDirectory(at: folder.narrationURL, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: clip.url, to: folder.narrationClipURL(for: line.id))
        narrationLines.append(line)
        return PlayingLine(clip: clip, startedAt: at)
    }

    /// Waits out whatever is left of the line, then the settling gap. Without narration a step
    /// ends as soon as its action does, as it always has.
    private func finish(_ line: PlayingLine?, options: ReplayOptions) async throws {
        guard options.narration != nil else { return }
        if let line, let now = recorder.currentSessionTime() {
            try await wait(NarrationTiming.remainingHold(clip: line.clip.duration, elapsed: now - line.startedAt))
        }
        try await wait(NarrationTiming.gap)
    }

    /// The intro and outro: a quiet beat at the edge of the video, the line, and another beat.
    private func speakEdge(_ slot: NarrationSlot, options: ReplayOptions) async throws {
        guard options.narration != nil else { return }
        if slot == .intro { try await wait(NarrationTiming.edgeHold) }
        if let line = try beginLine(slot, options: options, stepID: nil) {
            try await wait(line.clip.duration)
        }
        if slot == .outro { try await wait(NarrationTiming.edgeHold) } else { try await wait(NarrationTiming.gap) }
    }

    private func wait(_ seconds: TimeInterval) async throws {
        guard seconds > 0 else { return }
        try await Task.sleep(for: .seconds(seconds))
    }

    private func append(_ kind: ActionLog.Entry.Kind, point: CGPoint? = nil, rect: CGRect? = nil) throws {
        guard ownsRecording, let stepID = currentStepID, let t = recorder.currentSessionTime(), recorder.state == .recording else { return }
        try log?.append(ActionLog.Entry(t: t, stepID: stepID, kind: kind, point: point, rect: rect))
    }

    private func receive(_ event: BrowserEvent) {
        guard runTask != nil, state != .stopping else { return }
        // Launch reports its own failures. A close event still queued from the preceding take
        // must not cancel the next launch on the same host.
        if state == .launching, case .closed = event { return }
        switch event {
        case .navigationRefused: fail("navigationRefused")
        case .closed: fail("browserClosed")
        default: break
        }
        guard case .recording = state else { return }
        do {
            switch event {
            case .mouseMoved(let point): try append(.mouseMove, point: point)
            case .mouseDown(let point): try append(.mouseDown, point: point)
            case .mouseUp(let point): try append(.mouseUp, point: point)
            default: break
            }
        } catch { fail("persistenceFailed") }
    }

    private func fail(_ reason: String) {
        guard failureReason == nil else { return }
        failureReason = reason
        runTask?.cancel()
        interruptionTask = Task { [browser] in await browser.close() }
    }

    private var failurePhase: String {
        switch state {
        case .launching: "Launching the browser"
        case .rehearsing: "Rehearsal"
        case .preparingTake: "Preparing take"
        case .needsCredential: "Sign-in"
        case .recording: "Recording take"
        case .stopping: "Finalizing recording"
        default: "Browser replay"
        }
    }

    private var partialTakeDescription: String {
        sessionFolder == nil ? "" : " The partial take has been retained."
    }

    private func message(for reason: String) -> String {
        let description: String
        switch reason {
        case "navigationRefused": description = "The browser refused navigation outside the approved origins."
        case "browserClosed": description = "The browser closed before replay finished."
        case "recordingInterrupted": description = replayFailureDescription(ReplayError.recordingInterrupted)
        case "persistenceFailed": description = replayFailureDescription(ReplayError.persistenceFailed)
        default: description = "Browser replay failed. Check the spec and try again."
        }
        return description + partialTakeDescription
    }
}
