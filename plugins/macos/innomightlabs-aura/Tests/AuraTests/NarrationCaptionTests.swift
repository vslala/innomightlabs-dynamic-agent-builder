import XCTest
@testable import Aura

@MainActor
final class NarrationCaptionTests: XCTestCase {
    func testCaptionsFollowAnEditToTheNarration() async throws {
        let folder = SessionFolder.make(date: Date(), suffix: UUID().uuidString,
            baseDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("aura-captions"))
        try FileManager.default.createDirectory(at: folder.rootURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.rootURL) }
        try await TestMedia.writeVideo(to: folder.screenURL, seconds: 4)
        let line = NarrationLine(at: 0.5, text: "Old words.", duration: 1, stepID: nil)
        NarrationTranscript.build([line]).write(to: folder.transcriptURL)

        let review = ReviewViewModel(folder: folder)
        await review.load()
        for _ in 0..<100 where review.transcript == nil { try await Task.sleep(for: .milliseconds(20)) }
        try FileManager.default.createDirectory(at: folder.narrationURL, withIntermediateDirectories: true)
        try TestMedia.writeSilentAudio(to: folder.narrationClipURL(for: line.id), seconds: 1)
        XCTAssertTrue(review.apply(.setNarration(line)))
        var changed = line
        changed.text = "New words."
        XCTAssertTrue(review.apply(.setNarration(changed)))

        XCTAssertEqual(review.transcript?.plainText, "New words.")
        XCTAssertEqual(Transcript.load(from: folder.transcriptURL)?.plainText, "New words.")
        review.store?.undo()
        XCTAssertEqual(review.transcript?.plainText, "Old words.")
    }
}
