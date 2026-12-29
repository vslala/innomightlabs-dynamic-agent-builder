import XCTest
@testable import Aura

final class WholeTimelineTests: XCTestCase {
    private func scene(
        offset: TimeInterval, duration: TimeInterval = 10, words: [String] = [], hasCamera: Bool = false,
        _ change: (inout SessionEdit) -> Void = { _ in }
    ) -> WholeTimeline.Scene {
        var edit = SessionEdit.initial(duration: duration, cameraOverlay: [])
        change(&edit)
        let transcript = words.isEmpty ? nil : Transcript(
            source: "microphone", engine: "whisper",
            segments: [Transcript.Segment(
                id: 0, start: 1, end: 1 + Double(words.count), text: words.joined(separator: " "),
                words: words.enumerated().map {
                    Transcript.Word(id: $0.offset, start: 1 + Double($0.offset), end: 2 + Double($0.offset), text: $0.element)
                })])
        return .init(offset: offset, edit: edit, transcript: transcript, hasScreen: true, hasCamera: hasCamera)
    }

    private func split(_ scenes: [WholeTimeline.Scene], after change: (inout SessionEdit) -> Void) -> [SessionEdit] {
        let (joined, _) = WholeTimeline.join(scenes)
        var edited = joined
        change(&edited)
        return scenes.indices.map {
            WholeTimeline.apply(
                WholeTimeline.part($0, of: edited, scenes: scenes),
                since: WholeTimeline.part($0, of: joined, scenes: scenes), to: scenes[$0].edit)
        }
    }

    func testScenesAreLaidEndToEndWithTheirEditsMoved() {
        let line = NarrationLine(at: 2, text: "Second", duration: 1)
        let (whole, _) = WholeTimeline.join([
            scene(offset: 0),
            scene(offset: 10) {
                $0.narration = [line]
                $0.cuts = [Cut(span: TimeSpan(start: 4, end: 5), origin: .range)]
                $0.splitPoints = [3]
            },
        ])
        XCTAssertEqual(whole.recordingDuration, 20)
        XCTAssertEqual(whole.narration.map(\.at), [12])
        XCTAssertEqual(whole.cuts.map(\.span), [TimeSpan(start: 14, end: 15)])
        XCTAssertEqual(whole.splitPoints, [13])
    }

    func testNothingChangedLeavesEverySceneAsItWas() {
        let scenes = [
            scene(offset: 0, words: ["one"]) { $0.narration = [NarrationLine(at: 1.3, text: "a", duration: 2)] },
            scene(offset: 10, words: ["two"], hasCamera: true) { $0.markers = [EditMarker(at: 0.1, label: "m")] },
        ]
        XCTAssertEqual(split(scenes) { _ in }, scenes.map(\.edit))
    }

    func testAnEditGoesBackToTheSceneItFallsIn() {
        let scenes = [scene(offset: 0), scene(offset: 10)]
        let parts = split(scenes) {
            $0.cuts = [Cut(span: TimeSpan(start: 12, end: 13), origin: .range)]
        }
        XCTAssertEqual(parts[0], scenes[0].edit)
        XCTAssertEqual(parts[1].cuts.map(\.span), [TimeSpan(start: 2, end: 3)])
    }

    func testACutAcrossTwoScenesIsSharedAndJoinsBackAsOne() {
        var scenes = [scene(offset: 0), scene(offset: 10)]
        let parts = split(scenes) {
            $0.cuts = [Cut(span: TimeSpan(start: 8, end: 12), origin: .range)]
        }
        XCTAssertEqual(parts[0].cuts.map(\.span), [TimeSpan(start: 8, end: 10)])
        XCTAssertEqual(parts[1].cuts.map(\.span), [TimeSpan(start: 0, end: 2)])

        scenes[0].edit = parts[0]
        scenes[1].edit = parts[1]
        XCTAssertEqual(WholeTimeline.join(scenes).edit.cuts.map(\.span), [TimeSpan(start: 8, end: 12)])
    }

    func testAWordCutNamesTheWordOfItsOwnScene() {
        let scenes = [scene(offset: 0, words: ["a", "b"]), scene(offset: 10, words: ["c", "d"])]
        let (_, transcript) = WholeTimeline.join(scenes)
        XCTAssertEqual(transcript.allWords.map(\.id), [0, 1, 2, 3])
        XCTAssertEqual(transcript.allWords.map(\.start), [1, 2, 11, 12])

        let parts = split(scenes) {
            $0.cuts = [Cut(span: TimeSpan(start: 12, end: 13), origin: .word(id: 3, text: "d"))]
        }
        XCTAssertEqual(parts[1].cuts.map(\.origin), [.word(id: 1, text: "d")])
    }

    func testMutingOneSceneStaysWithThatScene() {
        let scenes = [scene(offset: 0), scene(offset: 10) { $0.audioLanes[0].muted = true }]
        let (whole, _) = WholeTimeline.join(scenes)
        XCTAssertEqual(whole.gain(for: .microphone, at: 5), 1)
        XCTAssertEqual(whole.gain(for: .microphone, at: 15), 0)
    }

    func testTheCameraShowsOnlyInScenesThatHaveOne() {
        let (whole, _) = WholeTimeline.join([scene(offset: 0), scene(offset: 10, hasCamera: true)])
        XCTAssertEqual(whole.overlay(at: 5)?.visible, false)
        XCTAssertEqual(whole.overlay(at: 15)?.visible, true)
    }

    func testRemovingALineRemovesItFromItsScene() {
        let scenes = [scene(offset: 0), scene(offset: 10) { $0.narration = [NarrationLine(at: 1, text: "gone", duration: 1)] }]
        let parts = split(scenes) { $0.narration = [] }
        XCTAssertTrue(parts[1].narration.isEmpty)
    }

    func testTheCursorDoesNotCarryIntoASceneWithoutOne() throws {
        let viewport = BrowserViewportMetadata(
            viewportRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            viewport: .init(width: 100, height: 100, devicePixelRatio: 1),
            frameSize: CGSize(width: 100, height: 100), pixelsPerCSSPixel: 1)
        let take = CursorPath(
            log: ActionLog(entries: [.init(t: 1, stepID: "a", kind: .mouseDown, point: CGPoint(x: 50, y: 50))]),
            viewport: viewport)

        let joined = try XCTUnwrap(CursorPath.joined([
            (take, TimeSpan(start: 0, end: 10)),
            (nil, TimeSpan(start: 10, end: 20)),
            (take, TimeSpan(start: 20, end: 30)),
        ]))

        XCTAssertEqual(joined.position(at: 5), CGPoint(x: 0.5, y: 0.5))
        XCTAssertNil(joined.position(at: 15))
        XCTAssertNil(joined.position(at: 20.5), "before the pointer first moves in that take")
        XCTAssertEqual(joined.position(at: 25), CGPoint(x: 0.5, y: 0.5))
        XCTAssertEqual(joined.ripples(at: 21).count, 1)
    }
}
