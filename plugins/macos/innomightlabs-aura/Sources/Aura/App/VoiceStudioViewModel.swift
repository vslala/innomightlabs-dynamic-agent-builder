import Foundation

/// Voice Studio: learns the person's voice from a sample, lets them pick a delivery by ear, and
/// speaks what they type.
///
/// App-wide, held by the settings window's presenter, so work carries on if the window closes.
@MainActor
final class VoiceStudioViewModel: ObservableObject {
    enum Activity: Equatable {
        case idle
        case recording
        case scanning(fraction: Double)
        case checkingSample
        case makingSamples(done: Int)
        case makingAudio(done: Int, of: Int)
        case comparingLengths
    }

    /// Which piece of audio is being heard.
    enum Playing: Equatable {
        case style(VoiceStyle)
        case narration
        case candidate(Int)
        case length(long: Bool)
    }

    /// The same sentence learnt from each sample, to be compared by ear.
    struct LengthComparison: Equatable {
        struct Version: Equatable {
            /// How much of the person's speech it learnt from.
            let sampleDuration: TimeInterval
            let spoken: [Float]
        }

        let short: Version
        let long: Version

        func version(long isLong: Bool) -> Version { isLong ? long : short }
    }

    /// A script spoken in full.
    struct Narration: Equatable {
        let script: String
        let samples: [Float]

        var duration: TimeInterval { Double(samples.count) / SpeechAudio.sampleRate }
    }

    @Published private(set) var profile: VoiceProfile?
    @Published private(set) var activity = Activity.idle
    @Published private(set) var problem: String?
    @Published private(set) var isSampleNoisy = false
    @Published private(set) var playing: Playing?
    /// The parts of an upload to choose from. Empty unless the choice is waiting to be made.
    @Published private(set) var candidates: [VoiceCandidate] = []
    @Published private(set) var comparison: LengthComparison?
    /// The audio last made, which is what can be played and saved.
    @Published private(set) var narration: Narration?
    /// Set while choosing a new voice over an existing one, which is kept until the new one works.
    @Published private(set) var isReplacing = false
    @Published var script = ""
    /// The person's statement that an uploaded voice is theirs to copy.
    @Published var hasPermission = false

    let engine: SpeechEngineHub
    /// The work behind the last Create Audio, so a test can wait for it.
    private(set) var audioTask: Task<Void, Never>?

    private var upload: ScannedUpload?
    private var scanTask: Task<ScannedUpload, Error>?

    private let store: VoiceProfileStore
    private let scanner: any SoundScanning
    private let recorder: any VoiceRecording
    private let player: any SpeechPlaying
    private let transcribe: @Sendable (URL) async throws -> String

    /// Longer than any recording or sample Aura makes itself.
    nonisolated private static let longestOwnFile: TimeInterval = 600

    init(
        engine: SpeechEngineHub,
        store: VoiceProfileStore = VoiceProfileStore(),
        recorder: any VoiceRecording = VoiceRecorder(),
        player: any SpeechPlaying = SpeechPlayer(),
        scanner: any SoundScanning = SystemSoundScanner(),
        transcribe: @escaping @Sendable (URL) async throws -> String = { url in
            try await SessionTranscriber().transcribe(microphoneURL: url).plainText
        }
    ) {
        self.engine = engine
        self.store = store
        self.recorder = recorder
        self.player = player
        self.scanner = scanner
        self.transcribe = transcribe
        profile = store.load()
        player.onFinished = { [weak self] in self?.playing = nil }
    }

    var microphoneLevel: Double { recorder.level }

    var sentences: [String] { SentenceSplitter.split(script) }

    var canMakeAudio: Bool { activity == .idle && profile?.style != nil && !sentences.isEmpty }

    /// The script has been edited since the audio was made from it.
    var isNarrationOutdated: Bool { narration.map { $0.script != script } ?? false }

    var hasLongSample: Bool { profile != nil && store.hasLongSample }

    // MARK: - Adding a voice

    func startRecording() async {
        guard activity == .idle else { return }
        stopPlaying()
        problem = nil
        activity = .recording
        do {
            try await recorder.start()
            // The page may have been left while macOS was asking for the microphone.
            if activity != .recording { recorder.discard() }
        } catch {
            activity = .idle
            problem = error.localizedDescription
        }
    }

    func finishRecording() async {
        guard activity == .recording, let recording = recorder.stop() else { return }
        defer { try? FileManager.default.removeItem(at: recording) }
        activity = .checkingSample
        do {
            guard VoiceScript.containsConsent(try await transcribe(recording)) else {
                return fail("Aura did not hear the last sentence, the one giving permission. Read the whole text.")
            }
            await learn(from: recording)
        } catch {
            fail(error.localizedDescription)
        }
    }

    func cancelRecording() {
        guard activity == .recording else { return }
        recorder.discard()
        activity = .idle
    }

    func beginReplacing() {
        stopPlaying()
        problem = nil
        hasPermission = false
        isReplacing = true
    }

    func cancelReplacing() {
        cancelRecording()
        cancelScan()
        discardChoices()
        problem = nil
        isReplacing = false
    }

    // MARK: - Choosing from an upload

    /// Looks through an uploaded file for clean speech, and offers parts of it to choose from.
    func upload(_ file: URL) async {
        guard activity == .idle, hasPermission else { return }
        stopPlaying()
        discardChoices()
        problem = nil
        activity = .scanning(fraction: 0)

        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in
                if case .scanning = self?.activity { self?.activity = .scanning(fraction: fraction) }
            }
        }
        let scanner = scanner
        let speakers = (try? engine.synthesizer()) as? any SpeakerComparing
        let task = Task {
            try await VoiceUpload.scan(file, using: scanner, comparing: speakers, progress: report)
        }
        scanTask = task
        do {
            let scanned = try await task.value
            guard !task.isCancelled else { return }
            upload = scanned
            candidates = scanned.candidates
            activity = .idle
        } catch {
            if !task.isCancelled { fail(error.localizedDescription) }
        }
    }

    func cancelScan() {
        guard case .scanning = activity else { return }
        scanTask?.cancel()
        activity = .idle
    }

    func play(_ candidate: VoiceCandidate) {
        guard activity == .idle else { return }
        play(candidate.samples, as: .candidate(candidate.id))
    }

    /// Learns the voice from the part the person says is theirs.
    func choose(_ candidate: VoiceCandidate) async {
        guard activity == .idle, let upload else { return }
        stopPlaying()
        problem = nil
        activity = .checkingSample
        do {
            var long: [Float]?
            if let speakers = try engine.synthesizer() as? any SpeakerComparing {
                long = try await VoiceUpload.longSample(for: candidate, in: upload, comparing: speakers)
            }
            try await adopt(candidate.samples, long: long, isNoisy: candidate.isNoisy)
        } catch {
            fail(error.localizedDescription)
        }
    }

    func discardChoices() {
        guard activity == .idle else { return }
        stopPlaying()
        upload = nil
        candidates = []
    }

    // MARK: - Adopting a sample

    private func learn(from recording: URL) async {
        do {
            let prepared = try await Self.prepare(recording)
            try await adopt(prepared.samples, long: nil, isNoisy: prepared.isNoisy)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func adopt(_ reference: [Float], long: [Float]?, isNoisy: Bool) async throws {
        profile = try store.create(reference: reference, longReference: long)
        isSampleNoisy = isNoisy
        isReplacing = false
        upload = nil
        candidates = []
        comparison = nil
        narration = nil
        activity = .idle
        await makeStyleSamples()
    }

    /// Off the main actor: it decodes and measures the whole file.
    nonisolated private static func prepare(_ file: URL) async throws -> VoiceSampleCheck.Prepared {
        try VoiceSampleCheck.prepare(SpeechAudioFile.read(file, maximumDuration: longestOwnFile))
    }

    // MARK: - Comparing sample lengths

    /// Speaks one sentence from each sample, in the chosen style.
    func compareLengths() async {
        guard activity == .idle, let style = profile?.style, hasLongSample else { return }
        stopPlaying()
        problem = nil
        activity = .comparingLengths
        do {
            var versions: [LengthComparison.Version] = []
            for reference in [store.referenceURL, store.longReferenceURL] {
                let voice = VoiceSample(audioURL: reference, text: "", style: style)
                versions.append(LengthComparison.Version(
                    sampleDuration: try SpeechAudioFile.duration(of: reference),
                    spoken: try await engine.synthesizer()
                        .synthesize(sentence: VoiceScript.styleSample, voice: voice)
                ))
            }
            comparison = LengthComparison(short: versions[0], long: versions[1])
            activity = .idle
        } catch {
            fail(error.localizedDescription)
        }
    }

    func playLength(long: Bool) {
        guard activity == .idle, let comparison else { return }
        play(comparison.version(long: long).spoken, as: .length(long: long))
    }

    func useLongSample(_ long: Bool) {
        guard var changed = profile else { return }
        changed.prefersLongSample = long
        save(changed)
    }

    // MARK: - Choosing a style

    /// Speaks the same sentence in each style that does not have it yet. Safe to call again
    /// after a failure or a quit part-way.
    func makeStyleSamples() async {
        guard activity == .idle, profile != nil else { return }
        problem = nil
        do {
            for (done, style) in VoiceStyle.allCases.enumerated() where !hasSample(style) {
                activity = .makingSamples(done: done)
                let samples = try await engine.synthesizer()
                    .synthesize(sentence: VoiceScript.styleSample, voice: voice(style))
                try SpeechAudioFile.writeAAC(samples, to: store.sampleURL(style))
            }
            activity = .idle
        } catch {
            fail(error.localizedDescription)
        }
    }

    func hasSample(_ style: VoiceStyle) -> Bool {
        FileManager.default.fileExists(atPath: store.sampleURL(style).path)
    }

    func play(_ style: VoiceStyle) {
        guard activity == .idle else { return }
        do {
            let samples = try SpeechAudioFile.read(store.sampleURL(style), maximumDuration: Self.longestOwnFile)
            play(samples, as: .style(style))
        } catch {
            problem = error.localizedDescription
        }
    }

    func choose(_ style: VoiceStyle) {
        guard var changed = profile else { return }
        changed.style = style
        // The lengths were compared in the old style.
        comparison = nil
        save(changed)
    }

    private func save(_ changed: VoiceProfile) {
        do {
            try store.save(changed)
            profile = changed
            narration = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: - Making and playing audio

    /// Speaks every sentence of the script, then joins them. Nothing plays until asked.
    func makeAudio() {
        guard canMakeAudio, let style = profile?.style else { return }
        stopPlaying()
        problem = nil
        narration = nil
        let script = script
        let sentences = sentences
        activity = .makingAudio(done: 0, of: sentences.count)

        audioTask = Task { [weak self] in
            guard let self else { return }
            var pieces: [(text: String, samples: [Float])] = []
            do {
                for sentence in sentences {
                    // Once cancelled, this task no longer owns `activity`.
                    guard !Task.isCancelled else { return }
                    activity = .makingAudio(done: pieces.count, of: sentences.count)
                    let samples = try await engine.synthesizer()
                        .synthesize(sentence: PronunciationStore().load().speakable(sentence), voice: voice(style))
                    pieces.append((sentence, samples))
                }
                guard !Task.isCancelled else { return }
                narration = Narration(script: script, samples: SpeechStitcher.stitch(pieces))
                activity = .idle
            } catch {
                if !Task.isCancelled { fail(error.localizedDescription) }
            }
        }
    }

    func cancelAudio() {
        audioTask?.cancel()
        if case .makingAudio = activity { activity = .idle }
    }

    func playNarration() {
        guard let narration else { return }
        play(narration.samples, as: .narration)
    }

    func stopPlaying() {
        player.stop()
        playing = nil
    }

    func save(to destination: URL) {
        guard let narration else { return }
        do { try SpeechAudioFile.writeAAC(narration.samples, to: destination) }
        catch { problem = error.localizedDescription }
    }

    // MARK: - Leaving and forgetting

    /// The page is no longer on screen: the microphone is let go and playback ends.
    func leave() {
        cancelRecording()
        cancelScan()
        cancelAudio()
        stopPlaying()
    }

    func deleteVoice() {
        guard activity == .idle else { return }
        stopPlaying()
        do {
            try store.delete()
            profile = nil
            narration = nil
            comparison = nil
            isReplacing = false
            isSampleNoisy = false
            hasPermission = false
        } catch {
            problem = error.localizedDescription
        }
    }

    func removeModel() {
        guard activity == .idle else { return }
        stopPlaying()
        engine.uninstall()
    }

    // MARK: -

    private func voice(_ style: VoiceStyle) -> VoiceSample {
        // Chatterbox learns from the audio alone, so there is no transcript to give it.
        let reference = profile.map(store.reference(for:)) ?? store.referenceURL
        return VoiceSample(audioURL: reference, text: "", style: style)
    }

    private func play(_ samples: [Float], as kind: Playing) {
        stopPlaying()
        do {
            try player.play(samples)
            playing = kind
        } catch {
            problem = error.localizedDescription
        }
    }

    private func fail(_ message: String) {
        activity = .idle
        problem = message
    }
}
