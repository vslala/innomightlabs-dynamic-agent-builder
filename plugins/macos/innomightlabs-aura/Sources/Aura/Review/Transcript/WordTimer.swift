import Foundation

/// Finds when each word of a spoken line is said.
protocol WordTimer: Sendable {
    /// - Returns: one span per word of `text`, from the start of the clip.
    func wordTimes(of words: [String], in clip: URL, duration: TimeInterval) async throws -> [TimeSpan]
}

/// Listens to the clip with the same on-device model that transcribes recordings.
actor WhisperWordTimer: WordTimer {
    private let transcriber = SessionTranscriber()
    /// The same line is often in a scene and in the whole video.
    private var heard: [String: [TimeSpan]] = [:]
    private var last: Task<[TimeSpan], any Error>?

    func wordTimes(of words: [String], in clip: URL, duration: TimeInterval) async throws -> [TimeSpan] {
        // One clip at a time: every open recording asks at once, and there is one model.
        let previous = last
        let next = Task {
            _ = await previous?.result
            return try await listen(for: words, in: clip, duration: duration)
        }
        last = next
        return try await next.value
    }

    private func listen(for words: [String], in clip: URL, duration: TimeInterval) async throws -> [TimeSpan] {
        let key = "\(duration) \(words.joined(separator: " "))"
        if let known = heard[key] { return known }
        let transcript = try await transcriber.transcribe(microphoneURL: clip, mediaDuration: duration)
        let times = WordAlignment.align(words, to: transcript.allWords, duration: duration)
        heard[key] = times
        return times
    }
}

/// Matches the words as written to the words as heard, which differ: an abbreviation is heard letter
/// by letter, a number as words. Pure.
enum WordAlignment {
    static func align(_ written: [String], to heard: [Transcript.Word], duration: TimeInterval) -> [TimeSpan] {
        let matches = matching(written.map(normalised), heard.map { normalised($0.text) })
        var times = [TimeSpan?](repeating: nil, count: written.count)
        for (word, other) in matches {
            times[word] = TimeSpan(start: min(heard[other].start, duration), end: min(heard[other].end, duration))
        }

        // Words that matched nothing share the time between the neighbours that did.
        var index = 0
        while index < written.count {
            guard times[index] == nil else { index += 1; continue }
            let last = (index..<written.count).prefix { times[$0] == nil }.last ?? index
            let start = index > 0 ? times[index - 1]?.end ?? 0 : 0
            let end = last + 1 < written.count ? times[last + 1]?.start ?? duration : duration
            let filled = spread(Array(written[index...last]), over: TimeSpan(start: start, end: max(start, end)))
            for (offset, span) in filled.enumerated() { times[index + offset] = span }
            index = last + 1
        }
        return times.compactMap { $0 }
    }

    /// Longer words take longer to say.
    static func spread(_ words: [String], over span: TimeSpan) -> [TimeSpan] {
        let letters = Double(max(1, words.reduce(0) { $0 + $1.count }))
        var start = span.start
        return words.map { word in
            let end = start + span.duration * Double(word.count) / letters
            defer { start = end }
            return TimeSpan(start: start, end: end)
        }
    }

    private static func normalised(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The longest run of words both share, in order, as pairs of positions.
    private static func matching(_ first: [String], _ second: [String]) -> [(Int, Int)] {
        var length = Array(repeating: Array(repeating: 0, count: second.count + 1), count: first.count + 1)
        for i in first.indices.reversed() {
            for j in second.indices.reversed() {
                length[i][j] = first[i] == second[j] ? length[i + 1][j + 1] + 1 : max(length[i + 1][j], length[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < first.count, j < second.count {
            if first[i] == second[j] {
                pairs.append((i, j))
                i += 1
                j += 1
            } else if length[i + 1][j] >= length[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return pairs
    }
}
