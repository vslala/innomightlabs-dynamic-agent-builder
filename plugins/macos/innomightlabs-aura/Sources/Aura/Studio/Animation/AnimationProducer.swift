import AgentKit
import AVFoundation
import Foundation

/// A line of an animated scene, spoken: its clip and how open the mouth is, thirty times a second.
struct SpokenLine: Equatable, Sendable {
    var text: String
    var who: String?
    var clip: URL
    var duration: TimeInterval
    var envelope: [Double]
}

/// Turns an animated scene into a video. The result is an ordinary recording with its narration
/// and sound effects beside it, so the editor treats it like any take.
@MainActor
struct AnimationProducer {
    static let envelopeRate = 30.0

    var browser: () throws -> any StageBrowsing
    var library = AssetLibrary()
    var sounds = SoundLibrary()
    /// Where recordings are kept.
    var recordings = SessionFolder.defaultBaseDirectory
    var voice: @MainActor () throws -> NarrationVoice.Resolved = { try NarrationVoice.resolve() }

    /// The renderer's description of what a script and an asset may say, by topic.
    func guide() async throws -> [String: JSONValue] {
        struct Guide: Decodable { var catalog: [String: JSONValue] }
        let folder = try Self.workspace()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(["catalog": true], into: folder)
        return try await withStage(folder) { try await $0.open(Guide.self).catalog }
    }

    /// A picture of one asset on its own, which also proves that it can be drawn.
    func picture(of kind: AssetKind, content: JSONValue, files: [URL]) async throws -> Data {
        let folder = try Self.workspace()
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in files {
            try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
        var scene: [String: JSONValue] = ["preview": ["kind": .string(kind.rawValue), "asset": content]]
        // What it names, such as the props a set holds, and every motion a combo may call.
        var assets: [AssetKind: [String: JSONValue]] = [:]
        for motion in library.latest(.motion) { assets[.motion, default: [:]][motion.name] = motion.content }
        var unread = StageScript.references(in: content)
        while let (kind, name) = unread.popLast() {
            guard assets[kind]?[name] == nil else { continue }
            let found = try library.load(kind, name)
            assets[kind, default: [:]][name] = found.content
            unread += StageScript.references(in: found.content)
        }
        for (kind, contents) in assets { scene["\(kind.rawValue)s"] = .object(contents) }
        try Self.write(scene, into: folder)
        return try await withStage(folder) { stage in
            _ = try await stage.open(PreviewAnswer.self)
            return try await stage.sheet(times: [])
        }
    }

    /// Chosen moments of a scene, without filming it.
    func preview(_ script: StageScript, times: [Double]?) async throws -> (report: StageReport, picture: Data) {
        let folder = try Self.workspace()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (pinned, assets) = try script.pinned(to: library)
        // Lines are not spoken for a preview, so their lengths are estimated.
        let speech = pinned.lines.map { line in
            let length = Double(line.text.count) / 14
            return JSONValue.object(["duration": .double(length), "envelope": .array([])])
        }
        try write(pinned, assets: assets, speech: speech, into: folder)
        return try await withStage(folder) { stage in
            let report = try await stage.open(Opened.self).report
            let chosen = times ?? (0..<6).map { report.duration * (Double($0) + 0.5) / 6 }
            return (report, try await stage.sheet(times: Array(chosen.prefix(12))))
        }
    }

    /// - Returns: the video, and what the renderer thinks would look wrong in it.
    func record(
        _ script: StageScript, preview: URL? = nil, narrationCache: URL, output: URL, status: @escaping (String) -> Void
    ) async throws -> (video: FinishedVideo, script: StageScript, problems: [String]) {
        let (pinned, assets) = try script.pinned(to: library)
        try checkSounds(pinned)
        status("Preparing the voices")
        let folder = try Self.workspace()
        defer {
            try? FileManager.default.removeItem(at: folder)
            if let preview { try? FileManager.default.removeItem(at: preview) }
        }
        let lines = try voiced(try await speak(pinned.lines, cache: narrationCache), pinned, assets: assets, into: folder)
        try write(pinned, assets: assets, speech: lines.map { line in
            .object(["duration": .double(line.duration), "envelope": .array(line.envelope.map { .double($0) })])
        }, into: folder)

        let session = SessionFolder.make(date: Date(), suffix: SessionFolder.randomSuffix(), baseDirectory: recordings)
        try FileManager.default.createDirectory(at: session.rootURL, withIntermediateDirectories: true)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: session.rootURL) } }

        status("Opening the stage")
        let report = try await withStage(folder, preview: preview) { stage in
            let report = try await stage.open(Opened.self).report
            try DiskSpace.require(seconds: report.duration, at: DiskSpace.bytesPerFilmedSecond, on: recordings)
            try await stage.film(report, to: session.url(for: .screen, segment: 0)) {
                status("Drawing the scene, \(Int($0 * 100))%")
            }
            return report
        }
        try write(report, lines: lines, to: session)

        status("Rendering the video")
        let review = ReviewViewModel(folder: session)
        defer { review.close() }
        await review.load()
        try await TakeEditor.opened(review).render(to: output)
        finished = true
        return (FinishedVideo(file: output, take: session.id, steps: 0), pinned, report.problems)
    }

    // MARK: - The scene's folder

    private struct Opened: Decodable { var report: StageReport }
    private struct PreviewAnswer: Decodable { var report: StageReport }

    private static func workspace() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aura-stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func write(_ scene: [String: JSONValue], into folder: URL) throws {
        try JSONEncoder().encode(JSONValue.object(scene)).write(to: folder.appendingPathComponent("scene.json"))
    }

    private func withStage<Result>(
        _ folder: URL, preview: URL? = nil, _ work: (StageSession) async throws -> Result
    ) async throws -> Result {
        let stage = try await StageSession.opening(try browser(), folder: folder, preview: preview)
        do {
            let result = try await work(stage)
            await stage.close()
            return result
        } catch {
            await stage.close()
            throw error
        }
    }

    /// Writes what the renderer needs: the script, the assets it names and their files.
    func write(_ script: StageScript, assets: [AssetKind: [String: LibraryAsset]], speech: [JSONValue], into folder: URL) throws {
        var scene: [String: JSONValue] = ["script": script.json, "speech": .array(speech), "fps": 60]
        // Choreography calls on moves the script does not name, so every motion goes along.
        var assets = assets
        for motion in library.latest(.motion) where assets[.motion]?[motion.name] == nil {
            assets[.motion, default: [:]][motion.name] = motion
        }
        for (kind, named) in assets {
            var contents: [String: JSONValue] = [:]
            for (reference, asset) in named {
                var content = asset.content
                // Each file is served under its own name, so two characters' models cannot collide.
                for file in asset.files {
                    if FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(asset.name)-\(asset.version)-\(file.lastPathComponent)").path) {
                        content = content.replacing(file.lastPathComponent, with: "\(asset.name)-\(asset.version)-\(file.lastPathComponent)")
                        continue
                    }
                    let name = "\(asset.name)-\(asset.version)-\(file.lastPathComponent)"
                    try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(name))
                    content = content.replacing(file.lastPathComponent, with: name)
                }
                contents[reference] = content
            }
            scene["\(kind.rawValue)s"] = .object(contents)
        }
        try Self.write(scene, into: folder)
    }

    // MARK: - Voice and sound

    /// Gives each speaker their own voice: the pitch their character asks for, `{"voice": {"pitch": -4}}`.
    private func voiced(
        _ lines: [SpokenLine], _ script: StageScript, assets: [AssetKind: [String: LibraryAsset]], into folder: URL
    ) throws -> [SpokenLine] {
        try lines.enumerated().map { index, line in
            guard let who = line.who, let member = script.value["cast"]?[who] else { return line }
            let character = member["character"]?.string.flatMap { assets[.character]?[$0]?.content } ?? member["character"]
            guard let semitones = character?["voice"]?["pitch"]?.number, semitones != 0 else { return line }
            let output = folder.appendingPathComponent("voice-\(index).m4a")
            try VoicePitch.shift(line.clip, semitones: min(8, max(-8, semitones)), to: output)
            var changed = line
            changed.clip = output
            changed.duration = try NarrationRenderer.duration(of: output)
            return changed
        }
    }

    private func checkSounds(_ script: StageScript) throws {
        let known = sounds.sounds.map(\.name)
        if let missing = script.sounds.first(where: { name in !known.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) {
            throw SoundLibrary.LibraryError.unknown(missing, known: known)
        }
    }

    private func speak(_ lines: [StageScript.Line], cache: URL) async throws -> [SpokenLine] {
        guard !lines.isEmpty else { return [] }
        let voice = try voice()
        let items = lines.enumerated().map { NarrationItem(slot: .step("l\($0.offset)"), text: $0.element.text) }
        let track = try await NarrationRenderer.render(
            items, voice: voice.sample, voiceID: voice.cacheID, using: voice.synthesizer, cacheDirectory: cache)
        return try zip(items, lines).map { item, line in
            guard let clip = track.clips[item.slot] else { throw NarrationRenderer.RenderError.unreadableClip }
            return SpokenLine(
                text: line.text, who: line.who, clip: clip.url, duration: clip.duration,
                envelope: try Self.envelope(of: clip.url))
        }
    }

    /// How loud a clip is, thirty times a second, from 0 to 1: how far the mouth opens.
    static func envelope(of url: URL) throws -> [Double] {
        let file = try AVAudioFile(forReading: url)
        let window = AVAudioFrameCount(file.processingFormat.sampleRate / envelopeRate)
        guard window > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: window) else {
            throw NarrationRenderer.RenderError.unreadableClip
        }
        var levels: [Double] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: window)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { break }
            let sum = (0..<Int(buffer.frameLength)).reduce(Float(0)) { $0 + samples[$1] * samples[$1] }
            levels.append(Double((sum / Float(buffer.frameLength)).squareRoot()))
        }
        let loud = levels.max() ?? 0
        guard loud > 0 else { return levels }
        return levels.map { level in
            let opening = level / loud
            return opening < 0.08 ? 0 : (min(1, opening * 1.3) * 100).rounded() / 100
        }
    }

    // MARK: - The recording

    /// What a recording holds besides its picture: when things were said and heard.
    private func write(_ report: StageReport, lines: [SpokenLine], to session: SessionFolder) throws {
        let events = try EventLogWriter(fileURL: session.eventsURL)
        defer { events.close() }
        try events.append(RecordingEvent(ts: 0, type: .recordStart, mediaTs: 0))
        try events.append(RecordingEvent(
            ts: 0, type: .trackStart, mediaTs: 0, label: TrackKind.screen.rawValue,
            path: session.url(for: .screen, segment: 0).lastPathComponent))
        try events.append(RecordingEvent(ts: report.duration, type: .recordStop, mediaTs: report.duration))
        try RecordingManifest(profile: RecordingProfile(tracks: [.screen]), startedAt: Date())
            .write(to: session.manifestURL)

        if !lines.isEmpty {
            try FileManager.default.createDirectory(at: session.narrationURL, withIntermediateDirectories: true)
            let narration = try zip(lines, report.lines).map { line, placed in
                let narrated = NarrationLine(at: placed.at, text: line.text, duration: line.duration, stepID: nil)
                try FileManager.default.copyItem(at: line.clip, to: session.narrationClipURL(for: narrated.id))
                return narrated
            }
            try JSONEncoder().encode(narration).write(to: session.narrationLinesURL, options: .atomic)
            NarrationTranscript.build(narration).write(to: session.transcriptURL)
        }
        let effects = try report.sounds.map {
            try sounds.make(SoundEffect(at: $0.at, name: $0.sound, gain: $0.gain), in: session.effectsURL)
        }
        if !effects.isEmpty {
            try JSONEncoder().encode(effects).write(to: session.effectListURL, options: .atomic)
        }
    }
}

extension JSONValue {
    /// Every string equal to `old`, replaced.
    func replacing(_ old: String, with new: String) -> JSONValue {
        switch self {
        case .string(old): .string(new)
        case .array(let values): .array(values.map { $0.replacing(old, with: new) })
        case .object(let object): .object(object.mapValues { $0.replacing(old, with: new) })
        default: self
        }
    }
}
