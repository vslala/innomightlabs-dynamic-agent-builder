import AgentKit
import AVFoundation
import XCTest
@testable import Aura

/// The whole video and its scenes, edited from either side, with real files.
@MainActor
final class SharedTimelineTests: XCTestCase {
    private var root: URL!
    private var store: ProjectStore!
    private var takes: TakeLibrary!
    private var project: StudioProject!
    private var shared: SharedTimeline!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = ProjectStore(root: root.appendingPathComponent("Projects"))
        takes = TakeLibrary(speech: SpeechEngineHub(), directory: root)
        project = try store.create(title: "Tour")
        let current = project!
        shared = SharedTimeline(store: store, takes: takes) { current }
    }

    override func tearDown() async throws {
        takes.loaded.forEach { takes.discard($0.folder.id) }
        try? FileManager.default.removeItem(at: root)
    }

    /// A two second take of a new scene.
    @discardableResult
    private func addScene(_ name: String) async throws -> SessionFolder {
        let order = store.scenes(project.id).count + 1
        let folder = SessionFolder.make(date: Date(), suffix: name, baseDirectory: root)
        try FileManager.default.createDirectory(at: folder.rootURL, withIntermediateDirectories: true)
        try Data(#"{"ts":0,"type":"record_start"}"#.utf8).write(to: folder.eventsURL)
        try await TestMedia.writeVideo(to: folder.screenURL, seconds: 2)
        var scene = VideoScene(id: name, name: name, order: order)
        scene.add(SceneTake(session: folder.id, file: "videos/take-1.mp4", duration: 2))
        try store.save(scene, in: project.id)
        return folder
    }

    private func whole() async throws -> ReviewViewModel {
        let synced = try await shared.sync()
        return try await takes.editor(try XCTUnwrap(synced)).review
    }

    private func edit(of folder: SessionFolder) async throws -> SessionEdit {
        let review = try await takes.editor(folder.id).review
        return try XCTUnwrap(review.document)
    }

    func testThereIsNoWholeVideoBeforeAScene() async throws {
        let recording = try await shared.sync()
        XCTAssertNil(recording)
    }

    func testTheWholeVideoIsARecordingMadeOfTheScenes() async throws {
        let first = try await addScene("intro")
        try await addScene("tour")

        let review = try await whole()

        XCTAssertEqual(review.folder.segmentURLs(for: .screen).map(\.lastPathComponent), ["screen.mov", "screen-1.mov"])
        XCTAssertEqual(review.duration.seconds, 4, accuracy: 0.05)
        XCTAssertEqual(review.document?.name, "Tour")
        XCTAssertEqual(review.markers.map(\.event.label), ["intro", "tour"])
        XCTAssertEqual(ReviewViewModel.title(of: first), "Tour · Scene 1: intro")
        let again = try await whole()
        XCTAssertTrue(again === review, "syncing again changes nothing")
    }

    func testEditingTheWholeVideoEditsTheSceneAndEditingASceneShowsInTheWhole() async throws {
        let first = try await addScene("intro")
        let second = try await addScene("tour")
        let review = try await whole()

        XCTAssertTrue(review.apply(.removeRange(TimeSpan(start: 2.5, end: 3))))
        try await shared.sync()

        let tour = try await edit(of: second)
        XCTAssertEqual(tour.cuts.map(\.span), [TimeSpan(start: 0.5, end: 1)])
        let intro = try await edit(of: first)
        XCTAssertTrue(intro.cuts.isEmpty)

        let introReview = try await takes.editor(first.id).review
        XCTAssertTrue(introReview.apply(.removeRange(TimeSpan(start: 0, end: 0.5))))
        try await shared.sync()

        XCTAssertEqual(review.document?.cuts.map(\.span), [TimeSpan(start: 0, end: 0.5), TimeSpan(start: 2.5, end: 3)])
    }

    func testALineWrittenOnTheWholeVideoTakesItsVoiceToTheScene() async throws {
        try await addScene("intro")
        let second = try await addScene("tour")
        let review = try await whole()
        let line = NarrationLine(at: 2.5, text: "Here it is", duration: 1)
        try FileManager.default.createDirectory(at: review.folder.narrationURL, withIntermediateDirectories: true)
        try TestMedia.writeSilentAudio(to: review.folder.narrationClipURL(for: line.id), seconds: 1)

        XCTAssertTrue(review.apply(.setNarration(line)))
        try await shared.sync()

        let tour = try await edit(of: second)
        XCTAssertEqual(tour.narration.map(\.at), [0.5])
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.narrationClipURL(for: line.id).path))
    }

    func testANewSceneReachesTheOpenEditorWithEarlierEditsKept() async throws {
        try await addScene("intro")
        let review = try await whole()
        XCTAssertTrue(review.apply(.removeRange(TimeSpan(start: 0.5, end: 1))))

        try await addScene("tour")
        let after = try await whole()

        XCTAssertTrue(after === review, "the window showing it stays with it")
        XCTAssertEqual(review.duration.seconds, 3.5, accuracy: 0.05)
        XCTAssertEqual(review.document?.cuts.map(\.span), [TimeSpan(start: 0.5, end: 1)])
    }

    func testTheirRecordingIsAddedAsACopyAndJoinsTheVideo() async throws {
        try await addScene("intro")
        let theirs = SessionFolder.make(date: Date(), suffix: "mine", baseDirectory: root)
        try FileManager.default.createDirectory(at: theirs.rootURL, withIntermediateDirectories: true)
        try Data(#"{"ts":0,"type":"record_start"}"#.utf8).write(to: theirs.eventsURL)
        try await TestMedia.writeVideo(to: theirs.screenURL, seconds: 2)

        let id = try await RecordingImport(store: store, project: project.id, takes: takes).add(theirs) { _ in }

        let scene = try XCTUnwrap(store.scenes(project.id).last)
        XCTAssertEqual(scene.id, id)
        XCTAssertEqual(scene.order, 2)
        XCTAssertNotEqual(scene.take?.session, theirs.id, "their recording is left alone")
        XCTAssertFalse(FileManager.default.fileExists(atPath: theirs.editURL.path))
        XCTAssertEqual(scene.take?.source, theirs.id)
        XCTAssertNil(scene.take?.file, "it is rendered only as part of the whole video")
        let review = try await whole()
        XCTAssertEqual(review.duration.seconds, 4, accuracy: 0.05)
    }

    func testOnlyThePersonsOwnEditsAreRememberedAsTheirs() async throws {
        try await addScene("intro")
        try await addScene("tour")
        let review = try await whole()

        _ = try await shared.agentEdit { try await $0.apply([.removeRange(TimeSpan(start: 0.5, end: 1))]) }
        XCTAssertEqual(store.scenes(project.id).map(\.take?.handEdited), [nil, nil])

        XCTAssertTrue(review.apply(.removeRange(TimeSpan(start: 2.5, end: 3))))
        try await shared.sync()
        XCTAssertEqual(store.scenes(project.id).map(\.take?.handEdited), [nil, true])
    }

    func testInnomightLabsEditsTheVideoStraightAwayAsOneUndoStep() async throws {
        try await addScene("intro")
        let review = try await whole()
        let agent = InnomightLabsAgent(suggester: FixedSuggester(operations: [
            .removeRange(TimeSpan(start: 0.2, end: 0.4)), .removeRange(TimeSpan(start: 1, end: 1.5)),
        ]))
        var said = ""

        for try await event in agent.openSession(editing: shared).send(AgentPrompt("Tighten it")) {
            if case .text(let chunk) = event { said += chunk }
        }

        XCTAssertEqual(review.document?.cuts.count, 2)
        XCTAssertTrue(said.hasPrefix("Done."), said)
        XCTAssertTrue(said.contains("⌘Z"), said)
        review.store?.undo()
        XCTAssertEqual(review.document?.cuts.count, 0)
    }

    func testARecordingOpensAsAProjectAndItsOriginalSurvivesDeletingIt() async throws {
        let theirs = SessionFolder.make(date: Date(), suffix: "mine", baseDirectory: root)
        try FileManager.default.createDirectory(at: theirs.rootURL, withIntermediateDirectories: true)
        try Data(#"{"ts":0,"type":"record_start"}"#.utf8).write(to: theirs.eventsURL)
        try await TestMedia.writeVideo(to: theirs.screenURL, seconds: 2)
        try store.delete(project.id)
        let model = StudioModel(takes: takes, recorder: RecordingController(), store: store)

        model.open(recording: theirs)
        let opened = try XCTUnwrap(model.selectedID)
        try await eventually { self.store.scenes(opened).first?.take != nil && model.selected?.importing == false }
        model.open(recording: theirs)
        XCTAssertEqual(model.projects.map(\.id), [opened], "opening it again shows the same project")
        let copy = try XCTUnwrap(store.scenes(opened).first?.take?.session)
        XCTAssertEqual(model.ownRecordings.map(\.id), [theirs.id], "copies are not listed as theirs")

        model.delete(opened, recordingsToo: false)
        try await eventually { !FileManager.default.fileExists(atPath: self.store.folder(opened).path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: theirs.rootURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(copy).path))
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    private struct FixedSuggester: EditSuggesting {
        let operations: [EditOperation]
        func suggest(instruction: String, context: EditSuggestionContext) async throws -> EditSuggestionResult {
            EditSuggestionResult(reply: "Done.", suggestions: operations.map { EditSuggestion(operation: $0) })
        }
    }

    func testExportRendersTheWholeVideoAsEdited() async throws {
        try await addScene("intro")
        try await addScene("tour")
        let review = try await whole()
        XCTAssertTrue(review.apply(.removeRange(TimeSpan(start: 1, end: 2))))

        let output = try await shared.export { _ in }

        let seconds = try await AVURLAsset(url: output).load(.duration).seconds
        XCTAssertEqual(seconds, 3, accuracy: 0.2)
    }
}
