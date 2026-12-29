import AVFoundation
import XCTest
@testable import Aura

/// Narration as the video's voice: where lines sit, when the picture waits for one, and the edits
/// that work on it as they do on a recorded voice.
final class NarrationVoiceTrackTests: XCTestCase {
    private func line(_ at: TimeInterval, _ duration: TimeInterval, _ text: String = "one two") -> NarrationLine {
        NarrationLine(at: at, text: text, duration: duration)
    }

    // MARK: - Room

    func testALineLongerThanItsRoomHoldsThePictureAtTheNextOne() {
        let edit = edit([line(1, 5), line(4, 2)])
        XCTAssertEqual(edit.duration, 12, accuracy: 0.001, "two seconds of the first line are left over")
        let hold = edit.timeMap.segments.first(where: \.isHold)
        XCTAssertEqual(hold?.source.start.seconds, 4)
        XCTAssertEqual(hold?.composition.duration.seconds, 2)
    }

    func testALineThatRunsPastTheEndHoldsTheLastFrame() {
        XCTAssertEqual(edit([line(8, 3)]).duration, 11, accuracy: 0.001)
        XCTAssertEqual(edit([line(8, 2)]).duration, 10, accuracy: 0.001)
    }

    func testARewriteMayRunOnButANewLineMayNotStartWhileAnotherSpeaks() throws {
        let first = line(1, 2), second = line(4, 2)
        var longer = first
        longer.duration = 6
        let edited = try edit([first, second]).applying(.setNarration(longer))
        XCTAssertEqual(edited.duration, 13, accuracy: 0.001)

        XCTAssertThrowsError(try edited.applying(.setNarration(line(2, 1)))) {
            XCTAssertEqual($0 as? EditOperationError, .narrationOverlaps)
        }
    }

    func testDraggingStaysBetweenTheNeighbours() {
        let lines = [line(1, 2), line(5, 1), line(8, 1)]
        let drag = { NarrationLayout.start(dragging: lines[1], to: $0, among: lines, recordingDuration: 10) }
        XCTAssertEqual(drag(4), 4)
        XCTAssertEqual(drag(0), 3, "not into the line before")
        XCTAssertEqual(drag(9), 7, "nor into the one after")
    }

    // MARK: - Words

    func testWordsKeepTheTimeTheyWereHeardAndFitALineThatHolds() {
        var spoken = line(2, 4, "the API works")
        spoken.wordTimes = [TimeSpan(start: 0, end: 0.5), TimeSpan(start: 0.5, end: 3), TimeSpan(start: 3, end: 4)]
        XCTAssertEqual(NarrationTranscript.build([spoken]).allWords.map(\.start), [2, 2.5, 5])

        // Only two seconds of the recording for four of speech: the words are fitted into them.
        let held = NarrationTranscript.build([spoken, line(4, 1)])
        XCTAssertEqual(held.segments[0].words.map(\.start), [2, 2.25, 3.5])
    }

    func testWrittenWordsAreMatchedToWhatWasHeard() {
        let heard = [("Ask", 0.0, 0.4), ("the", 0.4, 0.6), ("A", 0.6, 0.8), ("P", 0.8, 1.0), ("I.", 1.0, 1.3), ("Now", 2.0, 2.5)]
            .enumerated().map { Transcript.Word(id: $0.offset, start: $0.element.1, end: $0.element.2, text: $0.element.0) }
        let times = WordAlignment.align(["Ask", "the", "API.", "Now"], to: heard, duration: 2.5)
        XCTAssertEqual(times, [
            TimeSpan(start: 0, end: 0.4), TimeSpan(start: 0.4, end: 0.6),
            TimeSpan(start: 0.6, end: 2.0), TimeSpan(start: 2.0, end: 2.5),
        ])
        XCTAssertEqual(WordAlignment.align(["nothing", "heard"], to: [], duration: 1).count, 2)
    }

    @MainActor
    func testWordTimesArrivingFromElsewhereAreNotAnUndoStep() {
        var timed = line(1, 1)
        let store = EditDocumentStore(document: edit([timed]), fileURL: URL(fileURLWithPath: "/dev/null"))
        timed.wordTimes = [TimeSpan(start: 0, end: 0.5), TimeSpan(start: 0.5, end: 1)]

        store.replace(edit([timed]))

        XCTAssertEqual(store.document.narration.first?.wordTimes?.count, 2)
        XCTAssertFalse(store.canUndo)
    }

    // MARK: - Silences

    func testSilencesAreTheGapsBetweenLines() {
        let spoken = [TimeSpan(start: 1, end: 3), TimeSpan(start: 3.2, end: 5), TimeSpan(start: 7, end: 9)]
        let gaps = SilenceDetector.excluding(spoken, from: [TimeSpan(start: 0, end: 10)])
        XCTAssertEqual(gaps.map { ($0.start * 10).rounded() / 10 }, [0, 5.1, 9.1])
        XCTAssertEqual(gaps.map { ($0.end * 10).rounded() / 10 }, [0.9, 6.9, 10])
    }

    private func edit(_ lines: [NarrationLine]) -> SessionEdit {
        var edit = SessionEdit.initial(duration: 10)
        edit.narration = lines
        return edit
    }

    // MARK: - What plays

    @MainActor
    func testTheLeftoverOfALinePlaysWhileThePictureWaitsAndTheVoiceLaneMutesIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = SessionFolder.load(rootURL: root)
        try await TestMedia.writeVideo(to: folder.screenURL, seconds: 4)
        let spoken = line(1, 3), next = line(2, 1)
        try FileManager.default.createDirectory(at: folder.narrationURL, withIntermediateDirectories: true)
        for each in [spoken, next] {
            try TestMedia.writeSilentAudio(to: folder.narrationClipURL(for: each.id), seconds: each.duration)
        }
        var document = edit([spoken, next])
        document.recordingDuration = 4
        document.audioLanes[0].muted = true

        let probes = await SourceTrackProbe.probeAll(in: folder)
        let clips = [spoken.id: folder.narrationClipURL(for: spoken.id), next.id: folder.narrationClipURL(for: next.id)]
        let built = try await LayerInstructionCompositionBuilder().build(
            TimelineResolver.resolve(document: document, probes: probes, narrationClips: clips), maxRenderDimension: nil)

        XCTAssertEqual(built.duration.seconds, 6, accuracy: 0.05)
        let audio = try await built.asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
        let range = try await audio[0].load(.timeRange)
        XCTAssertEqual(range.end.seconds, 5, accuracy: 0.1, "one second of the first, then the whole second line")
        var start: Float = -1, end: Float = -1
        var ramp = CMTimeRange.zero
        XCTAssertTrue(try XCTUnwrap(built.audioMix?.inputParameters.first)
            .getVolumeRamp(for: .zero, startVolume: &start, endVolume: &end, timeRange: &ramp))
        XCTAssertEqual(start, 0, "muting the voice mutes the narration")
    }

    @MainActor
    func testWordTimesAreHeardOnceTheRecordingOpensWithoutCountingAsAnEdit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = SessionFolder.load(rootURL: root)
        try await TestMedia.writeVideo(to: folder.screenURL, seconds: 4)
        try Data(#"{"ts":0,"type":"record_start"}"#.utf8).write(to: folder.eventsURL)
        let spoken = line(1, 1)
        try FileManager.default.createDirectory(at: folder.narrationURL, withIntermediateDirectories: true)
        try TestMedia.writeSilentAudio(to: folder.narrationClipURL(for: spoken.id), seconds: 1)
        var document = edit([spoken])
        document.recordingDuration = 4
        try JSONEncoder().encode(document).write(to: folder.editURL)

        let review = ReviewViewModel(folder: folder, wordTimer: FixedTimer())
        await review.load()
        for _ in 0..<500 where review.document?.narration.first?.wordTimes == nil || review.peaks[.microphone] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(review.document?.narration.first?.wordTimes?.count, 2)
        XCTAssertEqual(review.store?.canUndo, false)
        XCTAssertNotNil(review.peaks[.microphone], "the voice lane draws the narration")
        review.close()
    }

    private struct FixedTimer: WordTimer {
        func wordTimes(of words: [String], in clip: URL, duration: TimeInterval) async throws -> [TimeSpan] {
            WordAlignment.spread(words, over: TimeSpan(start: 0, end: duration))
        }
    }
}
