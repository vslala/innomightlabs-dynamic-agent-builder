import XCTest
@testable import Aura

/// A tone standing in for speech, loud enough and long enough to pass unless asked otherwise.
func voiceTone(seconds: Double, amplitude: Float = 0.3) -> [Float] {
    (0..<Int(seconds * SpeechAudio.sampleRate)).map {
        amplitude * sin(Float($0) * 2 * .pi * 220 / Float(SpeechAudio.sampleRate))
    }
}

private func silence(_ seconds: Double) -> [Float] {
    [Float](repeating: 0, count: Int(seconds * SpeechAudio.sampleRate))
}

final class VoiceSampleCheckTests: XCTestCase {
    private func seconds(_ samples: [Float]) -> Double {
        Double(samples.count) / SpeechAudio.sampleRate
    }

    func testTrimsSilenceFromBothEndsAndLevelsTheVoice() throws {
        let prepared = try VoiceSampleCheck.prepare(silence(3) + voiceTone(seconds: 12, amplitude: 0.1) + silence(3))

        XCTAssertEqual(seconds(prepared.samples), 12.2, accuracy: 0.15)
        XCTAssertEqual(prepared.samples.map(abs).max()!, 0.89, accuracy: 0.001)
        XCTAssertFalse(prepared.isNoisy)
    }

    func testKeepsNoMoreThanTheModelNeeds() throws {
        let prepared = try VoiceSampleCheck.prepare(voiceTone(seconds: 60) + silence(8))

        XCTAssertEqual(seconds(prepared.samples), VoiceSampleCheck.maximumDuration, accuracy: 0.01)
    }

    func testRefusesTooLittleSpeechEvenInALongFile() {
        XCTAssertThrowsError(try VoiceSampleCheck.prepare(silence(20) + voiceTone(seconds: 4) + silence(20))) {
            XCTAssertEqual($0 as? VoiceSampleCheck.Issue, .tooShort(seconds: 4))
        }
    }

    func testRefusesSilenceAndAWhisperAsTooQuiet() {
        for audio in [[], silence(15), voiceTone(seconds: 15, amplitude: 0.01)] {
            XCTAssertThrowsError(try VoiceSampleCheck.prepare(audio)) {
                XCTAssertEqual($0 as? VoiceSampleCheck.Issue, .tooQuiet)
            }
        }
    }

    func testRefusesClippedAudio() {
        let clipped = voiceTone(seconds: 15, amplitude: 3).map { max(-1, min(1, $0)) }

        XCTAssertThrowsError(try VoiceSampleCheck.prepare(clipped)) {
            XCTAssertEqual($0 as? VoiceSampleCheck.Issue, .clipped)
        }
    }

    func testFlagsABackgroundThatIsCloseToTheVoice() throws {
        let noisy = (0..<8).flatMap { _ in voiceTone(seconds: 1.5) + voiceTone(seconds: 0.5, amplitude: 0.1) }

        XCTAssertTrue(try VoiceSampleCheck.prepare(noisy).isNoisy)
    }
}

final class SpeechStitcherTests: XCTestCase {
    private func count(_ seconds: Double) -> Int { Int(seconds * SpeechAudio.sampleRate) }

    private func quiet(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: count(seconds)) }

    func testPausesLongerAfterASentenceThanWhereOneWasSplit() {
        XCTAssertEqual(SpeechStitcher.pause(after: "Press create."), SpeechStitcher.sentencePause)
        XCTAssertEqual(SpeechStitcher.pause(after: "He said \"go!\""), SpeechStitcher.sentencePause)
        XCTAssertEqual(SpeechStitcher.pause(after: "First open the menu,"), SpeechStitcher.clausePause)
    }

    func testReplacesTheModelsDeadAirWithOnePause() {
        let padded = quiet(1) + voiceTone(seconds: 2) + quiet(1)

        let joined = SpeechStitcher.stitch([("One.", padded), ("Two.", padded)])

        // Each keeps a short margin either side of its speech.
        let expected = 2 * count(2.1) + count(SpeechStitcher.sentencePause)
        XCTAssertEqual(Double(joined.count), Double(expected), accuracy: Double(count(0.03)))
    }

    func testDoesNotCutAwayVeryQuietAudio() {
        XCTAssertEqual(SpeechStitcher.stitch([("Hm.", quiet(1))]).count, count(1))
    }
}

final class VoiceScriptTests: XCTestCase {
    func testHearsTheConsentSentenceAfterThePassage() {
        XCTAssertTrue(VoiceScript.containsConsent(VoiceScript.passage + " " + VoiceScript.consent))
    }

    func testForgivesMisheardWords() {
        XCTAssertTrue(VoiceScript.containsConsent("this is my own voice and I agree to ora copying it on his Mac"))
    }

    func testDoesNotTakeThePassageForConsent() {
        XCTAssertFalse(VoiceScript.containsConsent(VoiceScript.passage))
        XCTAssertFalse(VoiceScript.containsConsent(""))
        XCTAssertFalse(VoiceScript.containsConsent("This is my own voice on this Mac"))
    }
}

final class VoiceProfileStoreTests: XCTestCase {
    private var store: VoiceProfileStore!

    override func setUp() {
        store = VoiceProfileStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-voice-\(UUID().uuidString)", isDirectory: true))
    }

    override func tearDown() {
        try? store.delete()
    }

    func testAVoiceAndItsStyleSurviveARelaunch() throws {
        XCTAssertNil(store.load())

        var profile = try store.create(reference: voiceTone(seconds: 12))
        profile.style = .expressive
        try store.save(profile)

        XCTAssertEqual(VoiceProfileStore(directory: store.directory).load(), profile)
        let reference = try SpeechAudioFile.read(store.referenceURL, maximumDuration: 60)
        XCTAssertEqual(reference.count, voiceTone(seconds: 12).count)
    }

    func testANewVoiceDropsWhatWasSpokenFromTheOldOne() throws {
        _ = try store.create(reference: voiceTone(seconds: 12))
        try SpeechAudioFile.writeAAC(voiceTone(seconds: 1), to: store.sampleURL(.steady))

        _ = try store.create(reference: voiceTone(seconds: 12))

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.sampleURL(.steady).path))
    }

    func testAVoiceSavedBeforeThereWereLongerSamplesStillLoads() throws {
        _ = try store.create(reference: voiceTone(seconds: 12))
        try Data(#"{"createdAt":0,"style":"steady"}"#.utf8)
            .write(to: store.directory.appendingPathComponent("profile.json"))

        let profile = try XCTUnwrap(store.load())

        XCTAssertEqual(profile.style, .steady)
        XCTAssertFalse(profile.usesLongSample)
        XCTAssertEqual(store.reference(for: profile), store.referenceURL)
    }

    func testAVoiceWithoutItsRecordingIsNoVoice() throws {
        _ = try store.create(reference: voiceTone(seconds: 12))
        try FileManager.default.removeItem(at: store.referenceURL)

        XCTAssertNil(store.load())
    }
}
