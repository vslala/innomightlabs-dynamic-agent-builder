import Foundation

/// What a sound classifier heard in one short window of a recording.
struct SoundWindow: Equatable, Sendable {
    let start: TimeInterval
    let duration: TimeInterval
    /// Confidence, 0...1, that there is speech, and that there is music. Both can be high.
    let speech: Double
    let music: Double

    var end: TimeInterval { start + duration }
}

/// Finds the parts of a recording a voice can be learnt from: speech with no music, under it or
/// around it. Pure, over the classifier's windows, so it is tested without audio.
enum CleanSpeech {
    /// Set from the classifier's scores on a synthetic podcast: music alone scored 0.86 or more
    /// for music, talking over music mostly 0.4 or more, and speech alone usually under 0.25,
    /// with stray windows up to 0.36.
    private static let speechThreshold = 0.6
    private static let musicThreshold = 0.38
    /// A breath or a thought, which does not end a stretch.
    private static let longestPause: TimeInterval = 1.5

    static func stretches(in windows: [SoundWindow], atLeast minimum: TimeInterval) -> [TimeSpan] {
        var result: [TimeSpan] = []
        var current: TimeSpan?
        // Windows overlap, so nothing may begin before the last one with music in it ended.
        var musicEnd: TimeInterval = 0

        func close(before limit: TimeInterval = .infinity) {
            guard var stretch = current else { return }
            current = nil
            stretch.end = min(stretch.end, limit)
            if stretch.duration >= minimum { result.append(stretch) }
        }

        for window in windows.sorted(by: { $0.start < $1.start }) {
            if window.music >= musicThreshold {
                close(before: window.start)
                musicEnd = window.end
            } else if window.speech >= speechThreshold {
                let start = max(window.start, musicEnd)
                guard start < window.end else { continue }
                if let stretch = current, start - stretch.end <= longestPause {
                    current?.end = window.end
                } else {
                    close()
                    current = TimeSpan(start: start, end: window.end)
                }
            }
        }
        close()
        return result
    }

    /// Cuts stretches into equal parts no longer than `longest`. A stretch shorter than
    /// `shortest` is left out; `longest` should be at least twice `shortest`, so no part is.
    static func pieces(of stretches: [TimeSpan], longest: TimeInterval, shortest: TimeInterval) -> [TimeSpan] {
        stretches.filter { $0.duration >= shortest }.flatMap { stretch in
            let count = max(1, Int((stretch.duration / longest).rounded(.up)))
            let length = stretch.duration / Double(count)
            return (0..<count).map {
                TimeSpan(start: stretch.start + Double($0) * length, end: stretch.start + Double($0 + 1) * length)
            }
        }
    }

    /// Up to `count` pieces from across the recording, the cleanest of each part of it. Spread
    /// out so that in a conversation, more than one speaker is likely to be offered.
    static func spread(_ pieces: [TimeSpan], count: Int, windows: [SoundWindow]) -> [TimeSpan] {
        guard pieces.count > count else { return pieces }
        return (0..<count).map { part in
            let group = pieces[(part * pieces.count / count)..<((part + 1) * pieces.count / count)]
            return group.max { cleanliness($0, windows) < cleanliness($1, windows) }!
        }
    }

    private static func cleanliness(_ span: TimeSpan, _ windows: [SoundWindow]) -> Double {
        let inside = windows.filter { $0.start >= span.start && $0.end <= span.end }
        guard !inside.isEmpty else { return 0 }
        return inside.reduce(0) { $0 + $1.speech - $1.music } / Double(inside.count)
    }
}
