import CryptoKit
import XCTest
@testable import Aura

@MainActor
final class VoiceStudioViewModelTests: XCTestCase {
    private var root: URL!
    private var suite: String!
    private var store: VoiceProfileStore!
    private var synthesizer: FakeSynthesizer!
    private var recorder: FakeRecorder!
    private var player: FakePlayer!
    private var scanner: FakeScanner!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-studio-\(UUID().uuidString)", isDirectory: true)
        suite = "aura-studio-tests-\(UUID().uuidString)"
        store = VoiceProfileStore(directory: root.appendingPathComponent("voice"))
        synthesizer = FakeSynthesizer()
        recorder = FakeRecorder()
        player = FakePlayer()
        scanner = FakeScanner()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    // MARK: - Fakes

    /// Hears speech from start to end, unless given other windows.
    private final class FakeScanner: SoundScanning, @unchecked Sendable {
        var windows: [SoundWindow]?

        func scan(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [SoundWindow] {
            let duration = try SpeechAudioFile.duration(of: file)
            return windows ?? soundWindows([talking(duration)])
        }
    }

    private final class FakeSynthesizer: SpeechSynthesizing, SpeakerComparing, @unchecked Sendable {
        func similarities(of others: [[Float]], to reference: [Float]) async throws -> [Float] {
            others.map { _ in 0.9 }
        }

        private let lock = NSLock()
        private var calls: [(sentence: String, voice: VoiceSample)] = []
        var spoken: [(sentence: String, voice: VoiceSample)] { lock.withLock { calls } }
        var error: Error?

        func synthesize(sentence: String, voice: VoiceSample) async throws -> [Float] {
            lock.withLock { calls.append((sentence, voice)) }
            if let error { throw error }
            return voiceTone(seconds: 0.5)
        }
    }

    private final class FakeRecorder: VoiceRecording {
        var audio = voiceTone(seconds: 15)
        var isRecording = false
        var discarded = false
        let level = 0.0

        func start() async throws { isRecording = true }

        func stop() -> URL? {
            guard isRecording else { return nil }
            isRecording = false
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
            try? SpeechAudioFile.writeWAV(audio, to: url)
            return url
        }

        func discard() {
            isRecording = false
            discarded = true
        }
    }

    private final class FakePlayer: SpeechPlaying {
        var onFinished: (() -> Void)?
        /// What is playing now, if anything.
        var playing: [Float]?

        func play(_ samples: [Float]) throws { playing = samples }
        func stop() { playing = nil }

        func finish() {
            playing = nil
            onFinished?()
        }
    }

    private struct InstantDownloader: FileDownloading {
        let data: Data
        func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
            try data.write(to: destination)
        }
    }

    /// A hub whose model is "installed" and whose voice is the fake.
    private func readyHub() async -> SpeechEngineHub {
        let data = Data("model".utf8)
        let bundle = SpeechModelBundle(
            id: "test", feature: "Voice Studio", acceptanceKey: "Aura.testAcceptance",
            repository: "x/y", revision: "r", files: [
                .init(name: "m.bin", bytes: Int64(data.count),
                      sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            ],
            licenceName: "Test", licenceURL: URL(string: "https://example.com")!,
            modelCardURL: URL(string: "https://example.com")!
        )
        let installer = SpeechEngineInstaller(
            bundle: bundle, engineDirectory: root.appendingPathComponent("engine"),
            defaults: UserDefaults(suiteName: suite)!,
            downloader: InstantDownloader(data: data), freeSpace: { _ in 10_000_000_000 }
        )
        installer.beginEnabling()
        installer.acceptLicence()
        while !installer.isReady { await Task.yield() }
        let synthesizer = synthesizer!
        return SpeechEngineHub(installer: installer, makeEngine: { _ in synthesizer })
    }

    private func studio(heard: String = VoiceScript.consent) async -> VoiceStudioViewModel {
        VoiceStudioViewModel(
            engine: await readyHub(), store: store, recorder: recorder, player: player, scanner: scanner,
            transcribe: { _ in heard }
        )
    }

    /// A studio that already has a voice and a chosen style.
    private func studioWithVoice(style: VoiceStyle = .natural) async throws -> VoiceStudioViewModel {
        var profile = try store.create(reference: voiceTone(seconds: 12))
        profile.style = style
        try store.save(profile)
        return await studio()
    }

    private func audioFile(seconds: Double) throws -> URL {
        let url = root.appendingPathComponent("upload.wav")
        try SpeechAudioFile.writeWAV(voiceTone(seconds: seconds), to: url)
        return url
    }

    // MARK: - Adding a voice

    func testAReadingWithConsentBecomesAVoiceWithASampleInEachStyle() async {
        let model = await studio()

        await model.startRecording()
        XCTAssertEqual(model.activity, .recording)
        await model.finishRecording()

        XCTAssertNil(model.problem)
        XCTAssertEqual(model.activity, .idle)
        XCTAssertNotNil(model.profile)
        XCTAssertNil(model.profile?.style, "the person has yet to pick one")
        XCTAssertTrue(VoiceStyle.allCases.allSatisfy(model.hasSample))
        XCTAssertEqual(synthesizer.spoken.map(\.voice.style), VoiceStyle.allCases)
        XCTAssertEqual(Set(synthesizer.spoken.map(\.voice.audioURL)), [store.referenceURL])
    }

    func testAReadingWithoutTheConsentSentenceIsNotKept() async {
        let model = await studio(heard: VoiceScript.passage)

        await model.startRecording()
        await model.finishRecording()

        XCTAssertNil(model.profile)
        XCTAssertNil(store.load())
        XCTAssertNotNil(model.problem)
    }

    func testAPoorReadingSaysWhy() async {
        recorder.audio = voiceTone(seconds: 3)
        let model = await studio()

        await model.startRecording()
        await model.finishRecording()

        XCTAssertNil(model.profile)
        XCTAssertEqual(model.problem, VoiceSampleCheck.Issue.tooShort(seconds: 3).errorDescription)
    }

    func testLeavingThePageLetsTheMicrophoneGo() async {
        let model = await studio()
        await model.startRecording()

        model.leave()

        XCTAssertTrue(recorder.discarded)
        XCTAssertEqual(model.activity, .idle)
    }

    // MARK: - Uploading

    private func upload(seconds: Double, to model: VoiceStudioViewModel) async throws -> URL {
        let file = try audioFile(seconds: seconds)
        model.hasPermission = true
        await model.upload(file)
        return file
    }

    func testAnUploadNeedsThePersonsPermissionStatement() async throws {
        let file = try audioFile(seconds: 15)
        let model = await studio()

        await model.upload(file)

        XCTAssertTrue(model.candidates.isEmpty)
    }

    func testAnUploadIsNotLearntFromUntilAPartIsChosen() async throws {
        let model = await studio()

        let file = try await upload(seconds: 15, to: model)

        XCTAssertEqual(model.candidates.count, 1)
        XCTAssertNil(model.profile)
        XCTAssertNil(store.load())
        model.play(model.candidates[0])
        XCTAssertEqual(player.playing, model.candidates[0].samples)

        await model.choose(model.candidates[0])

        XCTAssertNotNil(model.profile)
        XCTAssertTrue(model.candidates.isEmpty)
        XCTAssertFalse(model.hasLongSample, "there was nothing more to add")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the person's own file is left alone")
    }

    func testTurningDownEveryPartLeavesNoVoice() async throws {
        let model = await studio()
        _ = try await upload(seconds: 15, to: model)

        model.discardChoices()

        XCTAssertTrue(model.candidates.isEmpty)
        XCTAssertNil(model.profile)
    }

    func testAFailedReplacementKeepsTheCurrentVoice() async throws {
        let model = try await studioWithVoice()
        let before = model.profile
        scanner.windows = soundWindows([music(30)])

        model.beginReplacing()
        _ = try await upload(seconds: 30, to: model)

        XCTAssertEqual(model.profile, before)
        XCTAssertEqual(store.load(), before)
        XCTAssertTrue(model.isReplacing)
        XCTAssertEqual(model.problem, VoiceUploadError.noCleanSpeech.errorDescription)
    }

    func testALongUploadGivesALongerSampleThatCanBeComparedAndUsed() async throws {
        let model = await studio()
        _ = try await upload(seconds: 90, to: model)
        await model.choose(model.candidates[0])
        model.choose(.natural)
        XCTAssertTrue(model.hasLongSample)
        XCTAssertEqual(model.profile?.usesLongSample, false, "the shorter one until they hear a difference")

        await model.compareLengths()
        XCTAssertNotNil(model.comparison)
        XCTAssertEqual(
            synthesizer.spoken.suffix(2).map(\.voice.audioURL), [store.referenceURL, store.longReferenceURL]
        )
        model.playLength(long: true)
        XCTAssertEqual(model.playing, .length(long: true))

        model.useLongSample(true)
        model.script = "Hello."
        model.makeAudio()
        await model.audioTask?.value

        XCTAssertEqual(store.load()?.usesLongSample, true)
        XCTAssertEqual(synthesizer.spoken.last?.voice.audioURL, store.longReferenceURL)
    }

    func testSamplesLeftUnmadeByAFailureAreMadeOnTheNextTry() async {
        synthesizer.error = SpeechEngineError.unavailable("out of memory")
        let model = await studio()
        await model.startRecording()
        await model.finishRecording()
        XCTAssertEqual(model.problem, "out of memory")
        XCTAssertNotNil(model.profile, "the voice itself was fine")

        synthesizer.error = nil
        await model.makeStyleSamples()

        XCTAssertTrue(VoiceStyle.allCases.allSatisfy(model.hasSample))
        XCTAssertNil(model.problem)
    }

    // MARK: - Choosing and speaking

    func testTheChosenStyleIsRememberedAndSpoken() async throws {
        let model = try await studioWithVoice(style: .natural)

        model.choose(.steady)
        model.script = "Open the dashboard. Then press create."
        model.makeAudio()
        await model.audioTask?.value

        XCTAssertEqual(store.load()?.style, .steady)
        XCTAssertEqual(synthesizer.spoken.map(\.sentence), ["Open the dashboard.", "Then press create."])
        XCTAssertEqual(synthesizer.spoken.map(\.voice.style), [.steady, .steady])
        XCTAssertEqual(model.activity, .idle)
    }

    func testEverySentenceIsJoinedIntoOneNarrationThatWaitsForPlay() async throws {
        let model = try await studioWithVoice()
        model.script = "One. Two. Three."

        model.makeAudio()
        await model.audioTask?.value

        let narration = try XCTUnwrap(model.narration)
        XCTAssertEqual(narration.duration, 3 * 0.5 + 2 * SpeechStitcher.sentencePause, accuracy: 0.01)
        XCTAssertNil(player.playing, "nothing plays until asked")

        model.playNarration()
        XCTAssertEqual(player.playing, narration.samples)
        XCTAssertEqual(model.playing, .narration)

        player.finish()
        XCTAssertNil(model.playing)
        model.playNarration()
        XCTAssertEqual(player.playing, narration.samples, "it can be heard again")

        let saved = root.appendingPathComponent("out.m4a")
        model.save(to: saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
    }

    func testEditingTheScriptMarksTheAudioAsOutdated() async throws {
        let model = try await studioWithVoice()
        model.script = "One."
        model.makeAudio()
        await model.audioTask?.value
        XCTAssertFalse(model.isNarrationOutdated)

        model.script = "One. Two."

        XCTAssertTrue(model.isNarrationOutdated)
        XCTAssertNotNil(model.narration, "the earlier audio is not thrown away")
    }

    func testCancellingKeepsNoAudio() async throws {
        let model = try await studioWithVoice()
        model.script = "One. Two."
        model.makeAudio()

        model.cancelAudio()
        await model.audioTask?.value

        XCTAssertEqual(model.activity, .idle)
        XCTAssertNil(model.narration)
    }

    func testNoAudioIsMadeWithoutAStyleOrAScript() async {
        let model = await studio()
        XCTAssertFalse(model.canMakeAudio)

        model.script = "Hello."
        XCTAssertFalse(model.canMakeAudio, "there is no voice yet")
    }

    func testNarrationUsesTheClonedVoiceWhenThereIsOne() async throws {
        let model = try await studioWithVoice(style: .expressive)
        let voice = try NarrationVoice.resolve(studio: model.engine, store: store)

        XCTAssertTrue(NarrationVoice.usesClone(studio: model.engine, store: store))
        XCTAssertTrue(voice.cacheID.hasPrefix("clone:"))
        XCTAssertEqual(voice.sample.style, .expressive)
        XCTAssertEqual(voice.sample.audioURL, store.referenceURL)
    }

    func testDeletingTheVoiceForgetsIt() async throws {
        let model = try await studioWithVoice()

        model.deleteVoice()

        XCTAssertNil(model.profile)
        XCTAssertNil(store.load())
    }
}
