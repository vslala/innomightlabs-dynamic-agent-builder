import XCTest
@testable import Aura

/// Classifier windows for stretches of one kind of sound, overlapping by half as the real ones do.
func soundWindows(_ parts: [(seconds: Double, speech: Double, music: Double)]) -> [SoundWindow] {
    var windows: [SoundWindow] = []
    var start = 0.0
    for part in parts {
        let end = start + part.seconds
        while start + 1 <= end + 0.001 {
            windows.append(SoundWindow(start: start, duration: 1, speech: part.speech, music: part.music))
            start += 0.5
        }
        start = end
    }
    return windows
}

func talking(_ seconds: Double) -> (seconds: Double, speech: Double, music: Double) { (seconds, 0.95, 0.1) }
func music(_ seconds: Double) -> (seconds: Double, speech: Double, music: Double) { (seconds, 0.05, 0.9) }
func talkingOverMusic(_ seconds: Double) -> (seconds: Double, speech: Double, music: Double) { (seconds, 0.9, 0.5) }
func pause(_ seconds: Double) -> (seconds: Double, speech: Double, music: Double) { (seconds, 0.05, 0.05) }

final class CleanSpeechTests: XCTestCase {
    func testSkipsAMusicIntroAndTalkingOverIt() {
        let windows = soundWindows([music(8), talkingOverMusic(4), talking(20), music(5)])

        let stretches = CleanSpeech.stretches(in: windows, atLeast: 10)

        XCTAssertEqual(stretches.count, 1)
        XCTAssertEqual(stretches[0].start, 12, accuracy: 0.6)
        XCTAssertEqual(stretches[0].end, 32, accuracy: 0.6)
        // Never reaching into the music on either side.
        XCTAssertGreaterThanOrEqual(stretches[0].start, 12)
        XCTAssertLessThanOrEqual(stretches[0].end, 32)
    }

    func testAShortPauseDoesNotEndAStretchButALongOneDoes() {
        let breath = CleanSpeech.stretches(in: soundWindows([talking(8), pause(1), talking(8)]), atLeast: 5)
        let silence = CleanSpeech.stretches(in: soundWindows([talking(8), pause(4), talking(8)]), atLeast: 5)

        XCTAssertEqual(breath.count, 1)
        XCTAssertEqual(silence.count, 2)
    }

    func testAMomentOfMusicEndsAStretch() {
        let stretches = CleanSpeech.stretches(in: soundWindows([talking(12), music(1), talking(12)]), atLeast: 10)

        XCTAssertEqual(stretches.count, 2)
        XCTAssertLessThanOrEqual(stretches[0].end, 12)
        XCTAssertGreaterThanOrEqual(stretches[1].start, 13)
    }

    func testCutsLongStretchesIntoPartsThatAreAllLongEnough() {
        let pieces = CleanSpeech.pieces(
            of: [TimeSpan(start: 0, end: 50), TimeSpan(start: 60, end: 65)], longest: 20, shortest: 10
        )

        XCTAssertEqual(pieces.count, 3)
        XCTAssertTrue(pieces.allSatisfy { $0.duration <= 20 && $0.duration >= 10 })
    }

    func testOffersPartsFromAllAlongTheRecording() {
        let pieces = (0..<20).map { TimeSpan(start: Double($0) * 10, end: Double($0 + 1) * 10) }

        let offered = CleanSpeech.spread(pieces, count: 5, windows: soundWindows([talking(200)]))

        XCTAssertEqual(offered.count, 5)
        for (part, span) in offered.enumerated() {
            XCTAssertTrue((Double(part) * 40..<Double(part + 1) * 40).contains(span.start))
        }
    }
}

final class VoiceUploadTests: XCTestCase {
    private var file: URL!

    override func setUpWithError() throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("aura-upload-\(UUID().uuidString).wav")
        try SpeechAudioFile.writeWAV(voiceTone(seconds: 120), to: file)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: file)
    }

    private struct Scanner: SoundScanning {
        let windows: [SoundWindow]
        func scan(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [SoundWindow] { windows }
    }

    /// Says the pieces alternate between the chosen person and someone else.
    private final class EveryOtherSpeaker: SpeakerComparing, @unchecked Sendable {
        private(set) var compared = 0
        private let other: Float
        static var same: EveryOtherSpeaker { EveryOtherSpeaker(other: 0.95) }

        init(other: Float = 0.5) { self.other = other }

        func similarities(of others: [[Float]], to reference: [Float]) async throws -> [Float] {
            compared = others.count
            return others.indices.map { $0.isMultiple(of: 2) ? other : 0.95 }
        }
    }

    private func scan(_ parts: [(seconds: Double, speech: Double, music: Double)]) async throws -> ScannedUpload {
        try await VoiceUpload.scan(file, using: Scanner(windows: soundWindows(parts)))
    }

    func testOffersOnlyCleanSpeech() async throws {
        let upload = try await scan([music(30), talking(60), music(30)])

        XCTAssertEqual(upload.candidates.count, 3)
        for candidate in upload.candidates {
            XCTAssertGreaterThanOrEqual(candidate.span.start, 30)
            XCTAssertLessThanOrEqual(candidate.span.end, 90)
            XCTAssertEqual(Double(candidate.samples.count) / SpeechAudio.sampleRate, candidate.span.duration, accuracy: 0.2)
        }
    }

    func testFlagsAPartWhereTheVoiceChanges() async throws {
        let windows = soundWindows([talking(120)])
        let same = try await VoiceUpload.scan(file, using: Scanner(windows: windows), comparing: EveryOtherSpeaker.same)
        let mixed = try await VoiceUpload.scan(file, using: Scanner(windows: windows), comparing: EveryOtherSpeaker())

        XCTAssertFalse(same.candidates.contains { $0.hasSeveralVoices })
        XCTAssertTrue(mixed.candidates.allSatisfy(\.hasSeveralVoices))
    }

    func testSaysSoWhenThereIsNoCleanStretch() async {
        do {
            _ = try await scan([music(60), talking(6), talkingOverMusic(40)])
            XCTFail("expected no choices")
        } catch {
            XCTAssertEqual(error as? VoiceUploadError, .noCleanSpeech)
        }
    }

    func testTheLongSampleAddsOnlyMoreOfTheSamePerson() async throws {
        let upload = try await scan([talking(120)])
        let chosen = upload.candidates[0]
        let speakers = EveryOtherSpeaker()

        let long = try await VoiceUpload.longSample(for: chosen, in: upload, comparing: speakers)

        let sample = try XCTUnwrap(long)
        XCTAssertEqual(Array(sample.prefix(chosen.samples.count)), chosen.samples, "the chosen part comes first")
        XCTAssertGreaterThan(speakers.compared, 0)
        XCTAssertLessThanOrEqual(Double(sample.count) / SpeechAudio.sampleRate, VoiceUpload.longSampleDuration)
    }

    func testThereIsNoLongSampleWhenTheRestIsSomeoneElse() async throws {
        struct Stranger: SpeakerComparing {
            func similarities(of others: [[Float]], to reference: [Float]) async throws -> [Float] {
                others.map { _ in 0.4 }
            }
        }
        let upload = try await scan([talking(120)])

        let long = try await VoiceUpload.longSample(for: upload.candidates[0], in: upload, comparing: Stranger())

        XCTAssertNil(long)
    }

    func testReadsOnlyTheAskedForPartOfAFile() throws {
        let part = try SpeechAudioFile.read(file, span: TimeSpan(start: 100, end: 130))

        XCTAssertEqual(Double(part.count) / SpeechAudio.sampleRate, 20, accuracy: 0.01)
    }
}
