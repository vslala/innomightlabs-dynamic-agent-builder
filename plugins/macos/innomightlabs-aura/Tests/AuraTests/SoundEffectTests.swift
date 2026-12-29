import AVFoundation
import XCTest
@testable import Aura

final class VolumeEnvelopeTests: XCTestCase {
    private func gain(_ ramps: [VolumeEnvelope.Ramp], at time: TimeInterval) -> Double {
        guard let ramp = ramps.first(where: { $0.start <= time && time < $0.end }) else { return -1 }
        return ramp.from + (ramp.to - ramp.from) * (time - ramp.start) / (ramp.end - ramp.start)
    }

    func testEffectsDipWhileSomeoneSpeaksAndComeBack() {
        let ramps = VolumeEnvelope.ramps(
            keyframes: [(0, 1)], changes: VolumeEnvelope.ducking([TimeSpan(start: 2, end: 3), TimeSpan(start: 3.4, end: 5)]),
            duration: 10)
        XCTAssertEqual(gain(ramps, at: 1), 1)
        XCTAssertEqual(gain(ramps, at: 1.85), 0.625, accuracy: 0.001, "easing down")
        XCTAssertEqual(gain(ramps, at: 3.2), VolumeEnvelope.duckedGain, "a short breath does not pump it up")
        XCTAssertEqual(gain(ramps, at: 6), 1)
        XCTAssertEqual(ramps.first?.start, 0)
        XCTAssertEqual(ramps.last?.end, 10)
    }

    func testARangeLowersOnTopOfTheLevelAlreadySet() {
        let ramps = VolumeEnvelope.ramps(
            keyframes: [(0, 0.8), (6, 0.4)], changes: [.init(span: TimeSpan(start: 2, end: 4), gain: 0.5)], duration: 10)
        XCTAssertEqual(gain(ramps, at: 1), 0.8, accuracy: 0.001)
        XCTAssertEqual(gain(ramps, at: 3), 0.4, accuracy: 0.001)
        XCTAssertEqual(gain(ramps, at: 5.5), 0.8, accuracy: 0.001)
        XCTAssertEqual(gain(ramps, at: 7), 0.4, accuracy: 0.001)
    }

    func testFadesRiseAndFallOverTheirStretch() {
        let ramps = VolumeEnvelope.ramps(
            keyframes: [(0, 1)],
            changes: [.init(span: TimeSpan(start: 0, end: 2), kind: .fadeIn, gain: 0),
                      .init(span: TimeSpan(start: 8, end: 10), kind: .fadeOut, gain: 0)],
            duration: 10)
        XCTAssertEqual(gain(ramps, at: 1), 0.5, accuracy: 0.001)
        XCTAssertEqual(gain(ramps, at: 5), 1)
        XCTAssertEqual(gain(ramps, at: 9), 0.5, accuracy: 0.001)
    }
}

final class SoundLibraryTests: XCTestCase {
    private var root: URL!
    private var library: SoundLibrary!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = SoundLibrary(folder: root.appendingPathComponent("Sounds"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testEveryBuiltInSoundIsAudibleAndEndsQuietly() {
        for sound in SoundSynth.allCases {
            let samples = sound.samples()
            XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.05, "\(sound) is heard")
            XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 0, 1, "\(sound) does not clip")
            XCTAssertLessThan(abs(samples.last ?? 1), 0.01, "\(sound) ends without a click")
        }
    }

    func testTheirOwnFilesComeFirstAndAreNotCopiedTwice() throws {
        let file = root.appendingPathComponent("swoosh.wav")
        try SoundSynth.whoosh.write(to: file)
        try library.add(file)
        try library.add(file)
        XCTAssertEqual(library.sounds.first?.name, "swoosh")
        XCTAssertEqual(library.sounds.filter { $0.file != nil }.count, 1)
        XCTAssertThrowsError(try library.add(root.appendingPathComponent("missing.wav")))
    }

    func testAnEffectGetsItsOwnCopyAndLength() throws {
        let effect = try library.make(SoundEffect(at: 1, name: "Chime"), in: root.appendingPathComponent("effects"))
        XCTAssertEqual(effect.name, "chime")
        XCTAssertEqual(effect.duration, 1.1, accuracy: 0.01)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("effects/\(effect.file)").path))
        XCTAssertThrowsError(try library.make(SoundEffect(at: 1, name: "kazoo"), in: root)) {
            XCTAssertTrue($0.localizedDescription.contains("chime"), "says what there is")
        }
    }
}

@MainActor
final class SoundEffectEditingTests: XCTestCase {
    private var root: URL!
    private var folder: SessionFolder!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        folder = SessionFolder.load(rootURL: root.appendingPathComponent("take"))
        try FileManager.default.createDirectory(at: folder.rootURL, withIntermediateDirectories: true)
        try await TestMedia.writeVideo(to: folder.screenURL, seconds: 4)
        try Data(#"{"ts":0,"type":"record_start"}"#.utf8).write(to: folder.eventsURL)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func editor() async throws -> TakeEditor {
        let review = ReviewViewModel(folder: folder, sounds: SoundLibrary(folder: root.appendingPathComponent("Sounds")))
        await review.load()
        return try await TakeEditor.opened(review)
    }

    func testAnAgentAddsMovesAndMixesEffects() async throws {
        let editor = try await editor()
        let review = editor.review

        let problems = try await editor.apply(
            #"[{"op":"set_effect","sound":"pop","t":1},{"op":"set_effect","sound":"chime","t":1.05,"gain":0.5},"#
            + #"{"op":"set_volume_range","lane":"effects","start":2,"end":3,"gain":0}]"#, count: 3)
        XCTAssertEqual(problems, [])
        let pop = try XCTUnwrap(review.document?.effects.first)
        XCTAssertEqual([pop.name, review.document?.effects.last?.name], ["pop", "chime"])

        _ = try await editor.apply(#"[{"op":"set_effect","id":"\#(pop.id)","gain":0.2}]"#, count: 1)
        XCTAssertEqual(review.document?.effects.first?.at, 1, "what it leaves out stays")
        XCTAssertEqual(review.document?.effects.first?.gain, 0.2)

        await review.settle()
        let item = try XCTUnwrap(review.player.currentItem)
        let tracks = try await item.asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 2, "overlapping effects play together")
        XCTAssertEqual(item.audioMix?.inputParameters.count, 2)
        XCTAssertEqual(review.buildDigest()?.sound?.effects.count, 2)
        XCTAssertEqual(review.buildDigest()?.sound?.ducked, ["effects"])

        let refused = try await editor.apply(#"[{"op":"set_effect","sound":"kazoo","t":1}]"#, count: 1)
        XCTAssertEqual(refused.count, 1)
        review.close()
    }

    func testEffectsMoveWithTheSceneIntoTheWholeVideoAndBack() {
        var edit = SessionEdit.initial(duration: 10, cameraOverlay: [])
        edit.effects = [SoundEffect(at: 2, name: "pop", file: "a.wav", duration: 1)]
        edit.volumeRanges = [VolumeRange(lane: .effects, span: TimeSpan(start: 1, end: 3))]
        let scenes = [
            WholeTimeline.Scene(offset: 0, edit: SessionEdit.initial(duration: 10, cameraOverlay: []), transcript: nil),
            WholeTimeline.Scene(offset: 10, edit: edit, transcript: nil),
        ]
        var (whole, _) = WholeTimeline.join(scenes)
        XCTAssertEqual(whole.effects.map(\.at), [12])
        XCTAssertEqual(whole.volumeRanges.map(\.span), [TimeSpan(start: 11, end: 13)])
        XCTAssertEqual(WholeTimeline.part(1, of: whole, scenes: scenes).effects, edit.effects)

        let before = WholeTimeline.part(0, of: whole, scenes: scenes)
        whole.effects[0].at = 4
        let after = WholeTimeline.part(0, of: whole, scenes: scenes)
        XCTAssertEqual(after.effects.map(\.at), [4], "dragged into the first scene")
        XCTAssertEqual(WholeTimeline.apply(after, since: before, to: scenes[0].edit).effects.map(\.at), [4])
        XCTAssertTrue(WholeTimeline.part(1, of: whole, scenes: scenes).effects.isEmpty)
    }

    func testATakesDrawingSoundsAreAddedAndPageSoundMakesWayForNarration() throws {
        let spec = DemoSpec(title: "Draw", startURL: URL(string: "https://pages.aura.invalid/a.html")!,
                            allowedOrigins: ["https://pages.aura.invalid"], window: SceneScript.window,
                            steps: [DemoStep(id: "one", action: .wait(seconds: 1), intent: "wait")], sound: true)
        let effect = SoundEffect(at: 1, name: "pen", file: "a.wav", duration: 0.9)
        let viewport = FrameReplayCapture.viewport(of: SceneScript.window)

        let operations = DemoEditSeed.operations(
            spec: spec, log: ActionLog(entries: []), viewport: viewport, narration: [], recordingDuration: 4, effects: [effect])

        let expected: [EditOperation] = [.setEffect(effect), .setLaneDucking(lane: .systemAudio, enabled: true)]
        XCTAssertEqual(operations, expected)
        XCTAssertEqual(try JSONDecoder().decode(DemoSpec.self, from: JSONEncoder().encode(spec)).sound, true)
    }
}
