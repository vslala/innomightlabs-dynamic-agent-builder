import Foundation

/// Speech made from text, fitted to a selection, before it is written as a clip.
struct SpokenText: Sendable {
    fileprivate let samples: [Float]
    /// How the speech meets the selection: stretched, padded, or the picture held.
    let fit: DurationFit
    let sentenceCount: Int
}

enum SpeechRenderError: Error, Equatable, LocalizedError {
    case nothingToSay

    var errorDescription: String? {
        switch self {
        case .nothingToSay: return "There is no text to speak."
        }
    }
}

/// Makes the clip that replaces a selection, in two steps so the user can be asked about a long
/// hold before anything is written.
///
/// `speak` is the slow part (one model call per sentence); `write` is quick. A replacement is
/// applied to the document only after `write` succeeds, so the edit never describes audio that
/// does not exist.
enum SpeechReplacementRenderer {
    /// Silence between sentences, which the model does not produce on its own.
    static let gapBetweenSentences: TimeInterval = 0.25

    /// - Parameters:
    ///   - selection: how long the words being replaced last, which the speech is fitted to.
    ///   - progress: fraction of sentences spoken, 0...1.
    static func speak(
        text: String,
        selection: TimeInterval,
        voice: VoiceSample,
        using synthesizer: any SpeechSynthesizing,
        pronunciations: Pronunciations = PronunciationStore().load(),
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> SpokenText {
        let sentences = SentenceSplitter.split(text)
        guard !sentences.isEmpty else { throw SpeechRenderError.nothingToSay }

        let rate = SpeechAudio.sampleRate
        let gap = [Float](repeating: 0, count: Int(gapBetweenSentences * rate))

        var joined: [Float] = []
        for (index, sentence) in sentences.enumerated() {
            try Task.checkCancellation()
            if index > 0 { joined += gap }
            joined += try await synthesizer.synthesize(sentence: pronunciations.speakable(sentence), voice: voice)
            progress(Double(index + 1) / Double(sentences.count))
        }

        let fit = DurationFitter.fit(speech: Double(joined.count) / rate, selection: selection)
        return SpokenText(samples: fitted(joined, to: fit, selection: selection), fit: fit, sentenceCount: sentences.count)
    }

    /// Speech at the pace the voice naturally has, with nothing to fit it to. For narration, which
    /// has no selection: the take is paced to the clip, not the clip to the take.
    static func speakNaturally(
        text: String,
        voice: VoiceSample,
        using synthesizer: any SpeechSynthesizing,
        pronunciations: Pronunciations = PronunciationStore().load(),
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> SpokenText {
        let sentences = SentenceSplitter.split(text)
        guard !sentences.isEmpty else { throw SpeechRenderError.nothingToSay }

        var pieces: [(text: String, samples: [Float])] = []
        for (index, sentence) in sentences.enumerated() {
            try Task.checkCancellation()
            let spoken = try await synthesizer.synthesize(sentence: pronunciations.speakable(sentence), voice: voice)
            pieces.append((sentence, spoken))
            progress(Double(index + 1) / Double(sentences.count))
        }
        let joined = SpeechStitcher.stitch(pieces)
        return SpokenText(
            samples: joined,
            fit: DurationFit(action: .hold, clipDuration: Double(joined.count) / SpeechAudio.sampleRate, hold: 0),
            sentenceCount: sentences.count
        )
    }

    /// Writes the clip. Atomic: a cancelled or failed write leaves nothing at `destination`.
    /// - Returns: the clip's length, which is what the document stores.
    @discardableResult
    static func write(_ spoken: SpokenText, to destination: URL) throws -> TimeInterval {
        let rate = SpeechAudio.sampleRate
        var samples = spoken.samples
        SpeechStitcher.applyEdgeFades(to: &samples)

        try SpeechAudioFile.writeAAC(samples, to: destination)
        return Double(samples.count) / rate
    }

    // MARK: - Fitting

    private static func fitted(_ samples: [Float], to fit: DurationFit, selection: TimeInterval) -> [Float] {
        let target = Int((fit.clipDuration * SpeechAudio.sampleRate).rounded())
        switch fit.action {
        case .stretch(let tempo):
            // Stretching lands within a few samples; trimmed or padded so the clip is exactly
            // the selection's length and the timeline never drifts by a rounding error.
            return exactly(TimeStretcher.stretch(samples, tempo: tempo, sampleRate: SpeechAudio.sampleRate), count: target)
        case .pad:
            return exactly(samples, count: target)
        case .hold:
            return samples
        }
    }

    private static func exactly(_ samples: [Float], count: Int) -> [Float] {
        if samples.count >= count { return Array(samples.prefix(count)) }
        return samples + [Float](repeating: 0, count: count - samples.count)
    }
}
