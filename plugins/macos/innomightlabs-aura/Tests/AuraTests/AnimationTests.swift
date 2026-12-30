import AgentKit
import AVFoundation
import XCTest
@testable import Aura

final class AnimationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("aura-animation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func library() throws -> AssetLibrary {
        let builtIn = folder.appendingPathComponent("builtin")
        try FileManager.default.createDirectory(at: builtIn, withIntermediateDirectories: true)
        try Data(#"{"guard":{"description":"Fists up","content":{"duration":1}}}"#.utf8)
            .write(to: builtIn.appendingPathComponent("motion.json"))
        return AssetLibrary(folder: folder.appendingPathComponent("Library"), builtIn: builtIn)
    }

    func testSavingAgainAddsAVersionAndKeepsTheOld() throws {
        let library = try library()
        try library.save(.character, name: "vesper", description: "first", content: ["body": ["height": 1]])
        let second = try library.save(.character, name: "vesper", description: "second", content: ["body": ["height": 2]])

        XCTAssertEqual(second.reference, "vesper@2")
        XCTAssertEqual(try library.load(.character, "vesper").description, "second")
        XCTAssertEqual(try library.load(.character, "vesper@1").content, ["body": ["height": 1]])
        XCTAssertThrowsError(try library.load(.character, "vesper@3"))
        XCTAssertThrowsError(try library.save(.character, name: "../escape", description: "", content: [:]))
        XCTAssertThrowsError(try library.load(.character, "../escape"))
    }

    func testABuiltInIsTheFirstVersionAndCanBeImproved() throws {
        let library = try library()
        XCTAssertEqual(try library.load(.motion, "guard").reference, "guard@1")

        XCTAssertEqual(try library.save(.motion, name: "guard", description: "Lower", content: ["duration": 2]).version, 2)
        XCTAssertEqual(try library.load(.motion, "guard@1").content, ["duration": 1])
        XCTAssertEqual(library.latest(.motion).map(\.reference), ["guard@2"])
    }

    func testAnAddedModelBecomesACharacterThatKeepsItsFileAndTerms() throws {
        let library = try library()
        let json = Data(#"{"extensions":{"VRMC_vrm":{"meta":{"authors":["Ada"],"licenseUrl":"https://example.com/l"}}}}"#.utf8)
        func word(_ value: Int) -> Data { Data((0..<4).map { UInt8(value >> ($0 * 8) & 0xff) }) }
        let model = folder.appendingPathComponent("My Hero.vrm")
        try (Data("glTF".utf8) + word(2) + word(20 + json.count) + word(json.count) + Data("JSON".utf8) + json).write(to: model)

        let added = try library.addModel(model)
        XCTAssertEqual(added.name, "my-hero")
        XCTAssertTrue(added.description.contains("Author: Ada."), added.description)
        XCTAssertTrue(added.description.contains("Licence: https://example.com/l."), added.description)

        let restyled = try library.save(.character, name: "my-hero", description: "Taller", content: added.content)
        XCTAssertEqual(restyled.files.map(\.lastPathComponent), ["model.vrm"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: restyled.files[0].path))
    }

    func testASceneIsPinnedToTheVersionsItWasFilmedWith() throws {
        let library = try library()
        try library.save(.character, name: "kite", description: "", content: ["body": [:]])
        let script = try StageScript([
            "scene": "duel", "duration": 2,
            "cast": ["kite": ["character": "kite", "stance": "guard"]],
            "actions": [["who": "kite", "do": "guard", "at": 0], ["who": "kite", "do": ["duration": 1], "at": 1]],
            "lines": [["at": 0, "say": "Ready.", "who": "kite"]],
        ])

        let (pinned, assets) = try script.pinned(to: library)
        try library.save(.character, name: "kite", description: "", content: ["body": ["height": 2]])

        XCTAssertEqual(pinned.value["cast"]?["kite"]?["character"], "kite@1")
        XCTAssertEqual(pinned.value["cast"]?["kite"]?["stance"], "guard@1")
        let done = pinned.value["actions"]?.array?.compactMap { $0["do"] }
        XCTAssertEqual(done, ["guard@1", ["duration": 1]] as [JSONValue])
        XCTAssertEqual(assets[.character]?.keys.sorted(), ["kite@1"])
        XCTAssertEqual(pinned.lines, [StageScript.Line(text: "Ready.", who: "kite")])
        XCTAssertTrue(pinned.markdown(number: 1).contains("kite@1"))
    }

    func testRefusesASceneItCouldNotKeep() {
        XCTAssertThrowsError(try StageScript(["scene": "Bad Name"]))
        XCTAssertThrowsError(try StageScript(["scene": "duel", "lines": [["say": "No time given"]]]))
    }

    func testReadsEncodedFramesAndRefusesACutOffFile() throws {
        let data = Data([0, 0, 0, 2, 1, 9, 9, 0, 0, 0, 1, 0, 7])
        XCTAssertEqual(try EncodedMovie.frames(in: data), [
            EncodedMovie.Frame(isKey: true, bytes: 5..<7), EncodedMovie.Frame(isKey: false, bytes: 12..<13),
        ])
        XCTAssertThrowsError(try EncodedMovie.frames(in: data.dropLast()))
        XCTAssertThrowsError(try EncodedMovie.frames(in: Data([0, 0])))
    }

    func testASceneAddsWhatItWritesOutToTheLibraryOnce() throws {
        let library = try library()
        let looks = "A plain courier in grey, for tests"
        let hero: JSONValue = ["description": .string(looks), "body": ["type": "aura-toon"]]
        let move: JSONValue = ["description": "A short still pose to hold", "duration": 1, "keys": [["t": 0]]]
        let script = try StageScript([
            "scene": "duel", "duration": 2,
            "cast": ["hero": ["character": hero]], "crowd": ["mob": ["character": hero, "count": 3]],
            "actions": [["who": "hero", "do": move, "at": 0]],
        ])

        let first = try script.harvested(into: library, project: "Video")
        let again = try script.harvested(into: library, project: "Video")

        XCTAssertEqual(Set(first.added.map(\.reference)), ["duel-character@1", "duel-move-1@1"])
        XCTAssertTrue(again.added.isEmpty, "the same content is not saved twice")
        XCTAssertEqual(first.script.value["cast"]?["hero"]?["character"], "duel-character@1")
        XCTAssertEqual(try library.load(.character, "duel-character").project, "Video")
        XCTAssertEqual(try library.load(.character, "duel-character").description, looks)
        XCTAssertNil(try library.load(.character, "duel-character").content["description"])
    }

    func testAWeakDescriptionIsWarnedAboutAndStillSaved() throws {
        let library = try library()
        let script = try StageScript([
            "scene": "duel", "duration": 2,
            "cast": ["hero": ["character": ["description": "A plain courier in grey clothes", "body": [:]]]],
            "crowd": ["mob": ["character": ["name": "drone", "body": ["type": "aura-toon"]]]],
        ])

        let result = try script.harvested(into: library, project: "Video")

        XCTAssertEqual(result.vague, ["character drone"])
        XCTAssertEqual(try library.load(.character, "drone").description, "Made for duel.")
        XCTAssertEqual(result.added.count, 2)
        XCTAssertTrue(AssetLibrary.descriptionWarning(result.vague).hasPrefix("Warning: character drone"))
    }

    func testAssetsNamedInsideOthersGoWithTheScene() throws {
        let library = try library()
        try library.save(.prop, name: "lantern", description: "", content: ["parts": []])
        try library.save(.set, name: "yard", description: "", content: ["things": [["prop": "lantern"]]])
        let script = try StageScript(["scene": "a", "duration": 1, "set": "yard", "cast": [:]])

        let (pinned, assets) = try script.pinned(to: library)

        XCTAssertEqual(pinned.value["set"], "yard@1")
        XCTAssertEqual(assets[.prop]?.keys.sorted(), ["lantern"])
    }

    func testComposedMusicLastsItsBarsAndDoesNotClip() {
        let score = Score(bpm: 120, sections: [.init(bars: 2, intensity: 0), .init(bars: 2, intensity: 3)], seed: 5)
        let samples = score.samples()

        XCTAssertEqual(Double(samples.count) / Score.rate, 9.5, accuracy: 0.01)
        XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 0, 1)
        XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.3)
        XCTAssertEqual(samples, score.samples(), "the same score is the same music")
    }

    func testAShiftedVoiceKeepsItsPace() throws {
        let input = folder.appendingPathComponent("in.wav"), output = folder.appendingPathComponent("out.m4a")
        try SoundSynth.chime.write(to: input)

        try VoicePitch.shift(input, semitones: -4, to: output)

        XCTAssertEqual(try NarrationRenderer.duration(of: output), 1.25, accuracy: 0.1)
    }

    func testRefusesToStartWhatWouldNotFit() throws {
        XCTAssertNoThrow(try DiskSpace.require(seconds: 60, at: 1_000_000, on: folder, free: 2_000_000_000))
        XCTAssertThrowsError(try DiskSpace.require(seconds: 180, at: 5_000_000, on: folder, free: 900_000_000)) {
            XCTAssertTrue($0.localizedDescription.contains("free some space"), $0.localizedDescription)
        }
    }

    /// The real renderer in the real hidden browser, on a Mac that has it installed.
    @MainActor
    func testFilmsAShortSceneWithItsSoundsAsAnOrdinaryTake() async throws {
        let engine = BrowserEngineInstaller()
        guard engine.isReady else { throw XCTSkip("The browser engine is not installed.") }
        let takes = TakeLibrary(speech: SpeechEngineHub(), directory: folder)
        let producer = AnimationProducer(
            browser: { try engine.browser() }, library: takes.assets, sounds: takes.sounds, recordings: folder)
        let script = try StageScript([
            "scene": "clash", "duration": 1, "set": "tram-depot",
            "cast": [
                "one": ["character": ["body": ["type": "aura-toon"]], "at": [.double(-0.4), 0, 0]],
                "two": ["character": ["body": ["type": "aura-toon", "hair": ["style": "bob"]]], "at": [.double(0.4), 0, 0]],
            ],
            "actions": [["who": "one", "do": "cross", "at": .double(0.1)]],
            "sounds": [["at": "one:contact", "sound": "pop"]],
        ])
        let output = folder.appendingPathComponent("clash.mp4")

        let made = try await producer.record(script, narrationCache: folder, output: output) { _ in }

        let asset = AVURLAsset(url: output)
        let video = try await asset.loadTracks(withMediaType: .video)
        let size = try await XCTUnwrap(video.first).load(.naturalSize)
        XCTAssertEqual(size.width, 3840)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, 1, accuracy: 0.05)
        XCTAssertEqual(made.problems, [])

        let session = try SessionFolder.recorded(made.video.take, in: folder)
        let edit = try JSONDecoder().decode(SessionEdit.self, from: Data(contentsOf: session.editURL))
        XCTAssertEqual(edit.effects.map(\.name), ["pop"])
        XCTAssertEqual(try XCTUnwrap(edit.effects.first).at, 0.44, accuracy: 0.01)
    }
}
