import Foundation

/// Joins sentences spoken one at a time into one narration that sounds like it was read through.
///
/// The model leaves an uneven stretch of dead air around each sentence, so that is trimmed off
/// and replaced with a pause chosen by how the text ended. Pure, so it is tested without a model.
enum SpeechStitcher {
    /// After a full stop, question or exclamation.
    static let sentencePause: TimeInterval = 0.4
    /// Where a long sentence had to be split, which should barely be heard.
    static let clausePause: TimeInterval = 0.12

    private static let frame: TimeInterval = 0.01
    private static let audibleLevel: Float = 0.01
    /// Kept either side of the speech, so soft consonants are not cut off.
    private static let padding: TimeInterval = 0.05
    private static let edgeFade: TimeInterval = 0.008

    static func stitch(_ pieces: [(text: String, samples: [Float])]) -> [Float] {
        var result: [Float] = []
        for (index, piece) in pieces.enumerated() {
            if index > 0 {
                result += silence(pause(after: pieces[index - 1].text))
            }
            var speech = trimmed(piece.samples)
            applyEdgeFades(to: &speech)
            result += speech
        }
        return result
    }

    static func pause(after text: String) -> TimeInterval {
        let ending = text.reversed().first { !"\"”')] ".contains($0) }
        return ending.map { ".!?…".contains($0) } == true ? sentencePause : clausePause
    }

    /// Fades both ends, so splicing the audio against silence cannot click.
    static func applyEdgeFades(to samples: inout [Float]) {
        let length = min(Int(edgeFade * SpeechAudio.sampleRate), samples.count / 2)
        for index in 0..<length {
            let gain = Float(index) / Float(length)
            samples[index] *= gain
            samples[samples.count - 1 - index] *= gain
        }
    }

    /// Without the quiet at both ends. Audio that is quiet throughout is left as it is.
    private static func trimmed(_ samples: [Float]) -> [Float] {
        let length = Int(frame * SpeechAudio.sampleRate)
        let audible = stride(from: 0, to: samples.count, by: length).filter { start in
            samples[start..<min(start + length, samples.count)].contains { abs($0) > audibleLevel }
        }
        guard let first = audible.first, let last = audible.last else { return samples }

        let margin = Int(padding * SpeechAudio.sampleRate)
        return Array(samples[max(0, first - margin)..<min(samples.count, last + length + margin)])
    }

    private static func silence(_ duration: TimeInterval) -> [Float] {
        [Float](repeating: 0, count: Int(duration * SpeechAudio.sampleRate))
    }
}
