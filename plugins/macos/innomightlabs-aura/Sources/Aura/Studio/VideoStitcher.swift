import AVFoundation
import Foundation

/// Joins the scenes' rendered videos into the whole video, without recording or rendering them
/// again. Captions are joined with each scene's offset.
enum VideoStitcher {
    enum StitchError: Error, LocalizedError {
        case empty
        case unreadable(String)
        case export(String)

        var errorDescription: String? {
            switch self {
            case .empty: "There are no recorded scenes yet."
            case .unreadable(let file): "\(file) could not be read."
            case .export(let reason): "The video could not be joined: \(reason)"
            }
        }
    }

    struct Joined {
        let composition: AVMutableComposition
        /// How long each scene runs.
        let durations: [CMTime]
        /// Set when the scenes are not all one size: each is scaled to the largest.
        let scaling: AVVideoComposition?
    }

    /// The scenes end to end.
    static func join(_ files: [URL]) async throws -> Joined {
        guard !files.isEmpty else { throw StitchError.empty }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw StitchError.export("no video track") }
        // Added with the first sound: an export refuses a track with nothing on it.
        var audio: AVMutableCompositionTrack?
        var cursor = CMTime.zero
        var durations: [CMTime] = []
        var sizes: [CGSize] = []
        for file in files {
            let asset = AVURLAsset(url: file)
            guard let picture = try await asset.loadTracks(withMediaType: .video).first else {
                throw StitchError.unreadable(file.lastPathComponent)
            }
            let duration = try await asset.load(.duration)
            let range = CMTimeRange(start: .zero, duration: duration)
            try video.insertTimeRange(range, of: picture, at: cursor)
            if let sound = try await asset.loadTracks(withMediaType: .audio).first {
                let soundDuration = CMTimeMinimum(try await sound.load(.timeRange).duration, duration)
                audio = audio ?? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                try audio?.insertTimeRange(CMTimeRange(start: .zero, duration: soundDuration), of: sound, at: cursor)
            }
            sizes.append(try await picture.load(.naturalSize))
            durations.append(duration)
            cursor = cursor + duration
        }
        return Joined(composition: composition, durations: durations,
                      scaling: scaling(video, sizes: sizes, durations: durations))
    }

    private static func scaling(_ track: AVCompositionTrack, sizes: [CGSize], durations: [CMTime]) -> AVVideoComposition? {
        guard Set(sizes.map { "\($0.width)x\($0.height)" }).count > 1,
              let largest = sizes.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        var cursor = CMTime.zero
        for (size, duration) in zip(sizes, durations) {
            let scale = min(largest.width / size.width, largest.height / size.height)
            layer.setTransform(
                CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(
                    translationX: (largest.width - size.width * scale) / 2, y: (largest.height - size.height * scale) / 2)),
                at: cursor)
            cursor = cursor + duration
        }
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.renderSize = largest
        composition.frameDuration = CMTime(value: 1, timescale: 60)
        composition.instructions = [instruction]
        return composition
    }

    static func export(_ files: [URL], to output: URL) async throws {
        let joined = try await join(files)
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: joined.composition, presetName: AVAssetExportPresetHEVCHighestQuality)
        else { throw StitchError.export("this Mac cannot encode it") }
        session.videoComposition = joined.scaling
        try await session.export(to: output, as: .mp4)

        var offset = 0.0
        var parts: [(String, TimeInterval)] = []
        for (file, duration) in zip(files, joined.durations) {
            let captions = file.deletingPathExtension().appendingPathExtension("srt")
            if let text = try? String(contentsOf: captions, encoding: .utf8) { parts.append((text, offset)) }
            offset += duration.seconds
        }
        let merged = mergedSubtitles(parts)
        if !merged.isEmpty {
            try Data(merged.utf8).write(to: output.deletingPathExtension().appendingPathExtension("srt"), options: .atomic)
        }
    }

    struct Cue: Equatable, Sendable {
        var start: TimeInterval
        var end: TimeInterval
        var text: String
    }

    static func cues(_ subtitles: String) -> [Cue] {
        subtitles.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n").compactMap { block in
            var lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timing = lines.firstIndex(where: { $0.contains(" --> ") }) else { return nil }
            let times = lines[timing].components(separatedBy: " --> ").compactMap(seconds)
            guard times.count == 2 else { return nil }
            lines.removeFirst(timing + 1)
            return Cue(start: times[0], end: times[1], text: lines.joined(separator: "\n"))
        }
    }

    /// SubRip files moved to their offsets and numbered as one.
    static func mergedSubtitles(_ parts: [(text: String, offset: TimeInterval)]) -> String {
        let moved = parts.flatMap { part in
            cues(part.text).map { Cue(start: $0.start + part.offset, end: $0.end + part.offset, text: $0.text) }
        }
        let blocks = moved.enumerated().map { "\($0.offset + 1)\n\(stamp($0.element.start)) --> \(stamp($0.element.end))\n\($0.element.text)" }
        return blocks.isEmpty ? "" : blocks.joined(separator: "\n\n") + "\n"
    }

    private static func seconds(_ stamp: String) -> TimeInterval? {
        let parts = stamp.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard parts.count == 3, let hours = Double(parts[0]), let minutes = Double(parts[1]), let rest = Double(parts[2])
        else { return nil }
        return hours * 3_600 + minutes * 60 + rest
    }

    private static func stamp(_ time: TimeInterval) -> String {
        let milliseconds = Int((time * 1_000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", milliseconds / 3_600_000, milliseconds / 60_000 % 60,
                      milliseconds / 1_000 % 60, milliseconds % 1_000)
    }
}
