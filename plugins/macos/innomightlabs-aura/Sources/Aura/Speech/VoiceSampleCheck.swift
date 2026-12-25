import Foundation

/// Decides whether audio is good enough to learn a voice from, and prepares it if so.
///
/// The model copies what it is given, noise and clipping included, so a bad sample is better
/// refused here than heard in every sentence afterwards. Pure, so it is tested without a model.
enum VoiceSampleCheck {
    static let minimumDuration: TimeInterval = 10
    /// The model reads at most the first 10 s closely; more only slows every sentence down.
    static let maximumDuration: TimeInterval = 20

    private static let frame: TimeInterval = 0.05
    /// The same floor silence removal uses: below it there is no speech.
    private static let silenceFloor = SilenceDetector.Options.default.floorDecibels
    private static let quietestSpeech: Double = -32
    private static let clippedLevel: Float = 0.99
    private static let clippedShare = 0.005
    private static let smallestNoiseMargin: Double = 20
    private static let peak: Float = 0.89
    private static let trimPadding: TimeInterval = 0.1

    enum Issue: Error, Equatable, LocalizedError {
        case tooShort(seconds: Int)
        case tooQuiet
        case clipped

        var errorDescription: String? {
            switch self {
            case .tooShort(let seconds):
                "That is only \(seconds) seconds of speech. Aura needs at least \(Int(minimumDuration))."
            case .tooQuiet:
                "That is too quiet to learn from. Move closer to the microphone, or turn its input level up."
            case .clipped:
                "That is distorted from being too loud. Move back from the microphone, or turn its input level down."
            }
        }
    }

    struct Prepared: Equatable, Sendable {
        /// Silence trimmed from both ends, capped, and brought to a common level.
        let samples: [Float]
        let isNoisy: Bool
    }

    static func prepare(_ samples: [Float], sampleRate: Double = SpeechAudio.sampleRate) throws -> Prepared {
        let frameLength = max(1, Int(frame * sampleRate))
        let levels = frameLevels(samples, frameLength: frameLength)
        try check(samples, levels: levels)

        // `check` found speech, so there is at least one frame over the floor.
        let first = levels.firstIndex { $0 > silenceFloor }!
        let last = levels.lastIndex { $0 > silenceFloor }!
        let padding = Int(trimPadding * sampleRate)
        let start = max(0, first * frameLength - padding)
        let end = min(samples.count, (last + 1) * frameLength + padding)

        let duration = Double(end - start) / sampleRate
        guard duration >= minimumDuration else { throw Issue.tooShort(seconds: Int(duration)) }

        // Over the whole recording: the lead-in and pauses are where the room can be heard.
        let quiet = percentile(0.1, of: levels) ?? 0
        let loud = percentile(0.9, of: levels.filter { $0 > silenceFloor }) ?? 0
        let kept = samples[start..<min(end, start + Int(maximumDuration * sampleRate))]
        return Prepared(samples: atCommonLevel(kept), isNoisy: loud - quiet < smallestNoiseMargin)
    }

    /// A short piece added to a sample: held to the same loudness, and brought to the same level.
    static func level(_ samples: [Float], sampleRate: Double = SpeechAudio.sampleRate) throws -> [Float] {
        try check(samples, levels: frameLevels(samples, frameLength: max(1, Int(frame * sampleRate))))
        return atCommonLevel(samples[...])
    }

    /// Loudness is judged on the speech alone, so long silences around it don't count.
    private static func check(_ samples: [Float], levels: [Double]) throws {
        guard let loud = percentile(0.9, of: levels.filter { $0 > silenceFloor }), loud >= quietestSpeech else {
            throw Issue.tooQuiet
        }
        let clipped = samples.count { abs($0) >= clippedLevel }
        guard Double(clipped) <= Double(samples.count) * clippedShare else { throw Issue.clipped }
    }

    private static func atCommonLevel(_ samples: ArraySlice<Float>) -> [Float] {
        let highest = samples.reduce(Float(0)) { max($0, abs($1)) }
        return samples.map { $0 * peak / highest }
    }

    private static func frameLevels(_ samples: [Float], frameLength: Int) -> [Double] {
        stride(from: 0, to: samples.count, by: frameLength).map { start in
            decibels(samples[start..<min(start + frameLength, samples.count)])
        }
    }

    private static func decibels(_ frame: ArraySlice<Float>) -> Double {
        let power = frame.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(frame.count)
        return power > 0 ? 10 * log10(power) : -120
    }

    private static func percentile(_ share: Double, of levels: [Double]) -> Double? {
        let sorted = levels.sorted()
        return sorted.isEmpty ? nil : sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))]
    }
}
