import Foundation

/// A take's captions. A browser take has no microphone to transcribe, but what is said, and when,
/// is already known, so the transcript the editor reads is written from the narration.
enum NarrationTranscript {
    /// Marks a transcript as written from narration rather than heard.
    static let engine = "aura-narration"

    static func build(_ lines: [NarrationLine]) -> Transcript {
        var wordID = 0
        let segments = lines.sorted { $0.at < $1.at }.enumerated().map { index, line in
            let words = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
            let characters = Double(words.reduce(0) { $0 + $1.count })
            var start = line.at
            let timed = words.map { word in
                // Longer words take longer to say: a good enough split for captions.
                let end = start + line.duration * Double(word.count) / max(1, characters)
                defer { start = end; wordID += 1 }
                return Transcript.Word(id: wordID, start: start, end: end, text: word)
            }
            return Transcript.Segment(
                id: index, start: line.at, end: line.at + line.duration, text: line.text, words: timed
            )
        }
        return Transcript(source: "narration", engine: engine, segments: segments)
    }
}
