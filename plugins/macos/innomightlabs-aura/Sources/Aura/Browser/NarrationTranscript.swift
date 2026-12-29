import Foundation

/// A take's captions. A browser take has no microphone to transcribe, but what is said, and when,
/// is already known, so the transcript the editor reads is written from the narration.
enum NarrationTranscript {
    /// Marks a transcript as written from narration rather than heard.
    static let engine = "aura-narration"

    static func build(_ lines: [NarrationLine], recordingDuration: TimeInterval = .infinity) -> Transcript {
        var wordID = 0
        let segments = NarrationLayout.place(lines, recordingDuration: recordingDuration)
            .enumerated().map { index, placed in
                let line = placed.line
                // A line that holds the picture has less of the recording than it has sound, and its
                // words are fitted into what it has.
                let scale = placed.hold > 0 ? placed.slot.duration / line.duration : 1
                let words = zip(line.words, times(of: line)).map { word, time in
                    defer { wordID += 1 }
                    return Transcript.Word(
                        id: wordID, start: line.at + time.start * scale, end: line.at + time.end * scale, text: word)
                }
                return Transcript.Segment(
                    id: index, start: line.at, end: line.at + line.duration * scale, text: line.text, words: words
                )
            }
        return Transcript(source: "narration", engine: engine, segments: segments)
    }

    /// When each word is said: as heard from the clip, or until then by its share of the letters.
    static func times(of line: NarrationLine) -> [TimeSpan] {
        let words = line.words
        if let heard = line.wordTimes, heard.count == words.count { return heard }
        return WordAlignment.spread(words, over: TimeSpan(start: 0, end: line.duration))
    }
}
