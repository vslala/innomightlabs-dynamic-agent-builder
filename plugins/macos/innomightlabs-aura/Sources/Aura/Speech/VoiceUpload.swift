import Foundation

/// Tells whether stretches of audio are the same person speaking.
protocol SpeakerComparing: Sendable {
    /// How alike each of `others` sounds to `reference`, -1...1.
    func similarities(of others: [[Float]], to reference: [Float]) async throws -> [Float]
}

/// A part of an upload the person can listen to and say "that is me".
struct VoiceCandidate: Identifiable, Equatable, Sendable {
    let id: Int
    /// Where it is in the file.
    let span: TimeSpan
    /// Exactly what would be learnt from.
    let samples: [Float]
    let isNoisy: Bool
    /// The voice changes part-way, as when a host and guest talk back to back. A hint only: the
    /// person decides by listening.
    var hasSeveralVoices = false
}

struct ScannedUpload: Sendable {
    let file: URL
    let windows: [SoundWindow]
    let candidates: [VoiceCandidate]
}

enum VoiceUploadError: Error, LocalizedError, Equatable {
    case noCleanSpeech

    var errorDescription: String? {
        "Aura found no stretch of \(Int(VoiceSampleCheck.minimumDuration)) seconds of clear speech without music."
    }
}

/// Turns an uploaded recording, which may be a whole podcast with music and several people, into
/// a choice of clean parts, and then into the audio a voice is learnt from.
enum VoiceUpload {
    static let longestFile: TimeInterval = 3 * 3_600
    static let longSampleDuration: TimeInterval = 60

    private static let choices = 5
    /// Cosine similarity between voice fingerprints above which two stretches are one speaker.
    /// With this model and six synthetic voices, one voice against itself scored 0.93 or more
    /// and two different voices 0.84 or less. Real voices vary more; adjust if this misjudges.
    static let sameSpeaker: Float = 0.86
    /// Long enough for a fingerprint, short enough to notice a second voice.
    private static let voiceCheckPart: TimeInterval = 5

    private static let extraLongest: TimeInterval = 8
    private static let extraShortest: TimeInterval = 4
    /// Bounds the work on a long file whose other speech is mostly someone else.
    private static let mostCompared = 40
    /// Less added than this is not worth calling a longer sample.
    private static let leastAdded: TimeInterval = 10
    private static let joinPause: TimeInterval = 0.3

    static func scan(
        _ file: URL,
        using scanner: any SoundScanning,
        comparing speakers: (any SpeakerComparing)? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> ScannedUpload {
        guard try SpeechAudioFile.duration(of: file) <= longestFile else {
            throw SpeechAudioFileError.tooLong(minutes: Int(longestFile / 60))
        }
        let windows = try await scanner.scan(file, progress: progress)

        let minimum = VoiceSampleCheck.minimumDuration
        let stretches = CleanSpeech.stretches(in: windows, atLeast: minimum)
        let pieces = CleanSpeech.pieces(of: stretches, longest: VoiceSampleCheck.maximumDuration, shortest: minimum)

        var candidates: [VoiceCandidate] = []
        var refused: Error = VoiceUploadError.noCleanSpeech
        for span in CleanSpeech.spread(pieces, count: choices, windows: windows) {
            try Task.checkCancellation()
            do {
                let prepared = try VoiceSampleCheck.prepare(SpeechAudioFile.read(file, span: span))
                candidates.append(VoiceCandidate(
                    id: candidates.count, span: span, samples: prepared.samples, isNoisy: prepared.isNoisy
                ))
            } catch let issue as VoiceSampleCheck.Issue {
                refused = issue
            }
        }
        guard !candidates.isEmpty else { throw refused }
        if let speakers {
            for index in candidates.indices {
                try Task.checkCancellation()
                candidates[index].hasSeveralVoices = try await voiceChanges(in: candidates[index].samples, speakers)
            }
        }
        return ScannedUpload(file: file, windows: windows, candidates: candidates)
    }

    private static func voiceChanges(in samples: [Float], _ speakers: any SpeakerComparing) async throws -> Bool {
        let length = Int(voiceCheckPart * SpeechAudio.sampleRate)
        let parts = (0..<max(1, samples.count / length)).map { index in
            let end = index == samples.count / length - 1 ? samples.count : (index + 1) * length
            return Array(samples[index * length..<min(end, samples.count)])
        }
        guard parts.count > 1 else { return false }
        return try await speakers.similarities(of: Array(parts.dropFirst()), to: parts[0])
            .contains { $0 < sameSpeaker }
    }

    /// The chosen part followed by more of the same person, up to `longSampleDuration`. The
    /// chosen part comes first because the model learns most from the opening seconds.
    ///
    /// - Returns: nil when there is too little more of them to matter.
    static func longSample(
        for candidate: VoiceCandidate,
        in upload: ScannedUpload,
        comparing speakers: any SpeakerComparing
    ) async throws -> [Float]? {
        let stretches = CleanSpeech.stretches(in: upload.windows, atLeast: extraShortest)
        let others = CleanSpeech.pieces(of: stretches, longest: extraLongest, shortest: extraShortest)
            .filter { $0.end <= candidate.span.start || $0.start >= candidate.span.end }
            .prefix(mostCompared)
        let audio = try others.map { try SpeechAudioFile.read(upload.file, span: $0) }
        guard !audio.isEmpty else { return nil }

        let scores = try await speakers.similarities(of: audio, to: candidate.samples)
        let rate = SpeechAudio.sampleRate
        let pause = [Float](repeating: 0, count: Int(joinPause * rate))
        let limit = Int(longSampleDuration * rate)

        var sample = candidate.samples
        for (piece, score) in zip(audio, scores) where score >= sameSpeaker && sample.count < limit {
            // A piece that is too quiet or clipped on its own would only blur the voice.
            guard let prepared = try? VoiceSampleCheck.level(piece) else { continue }
            sample += pause + prepared.prefix(max(0, limit - sample.count - pause.count))
        }
        let added = Double(sample.count - candidate.samples.count) / rate
        return added >= leastAdded ? sample : nil
    }
}
