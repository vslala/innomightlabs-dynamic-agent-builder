import CoreMedia
import Foundation

/// Where narration lines sit and what they ask of the picture. Pure.
///
/// A line has the room up to the next line, or to the end of the recording. One that is longer than
/// its room does not talk over the next: the picture waits at the end of the room while it finishes.
enum NarrationLayout {
    struct Placed: Equatable {
        let line: NarrationLine
        /// The stretch of the recording the line plays over.
        let slot: TimeSpan
        /// How much of the line is left when the slot ends, with the picture held.
        var hold: TimeInterval {
            let left = line.duration - slot.duration
            return left > SpeechReplacement.holdTolerance ? left : 0
        }
    }

    static func place(_ lines: [NarrationLine], recordingDuration: TimeInterval) -> [Placed] {
        let ordered = lines.sorted { $0.at < $1.at }
        return ordered.enumerated().map { index, line in
            let room = index + 1 < ordered.count ? ordered[index + 1].at : max(line.at, recordingDuration)
            return Placed(line: line, slot: TimeSpan(start: line.at, end: max(line.at, min(line.end, room))))
        }
    }

    static func holds(_ lines: [NarrationLine], recordingDuration: TimeInterval) -> [TimeMap.Hold] {
        place(lines, recordingDuration: recordingDuration).filter { $0.hold > 0 }.map {
            TimeMap.Hold(at: Timeline.time(seconds: $0.slot.end), duration: Timeline.time(seconds: $0.hold))
        }
    }

    /// Where a line dragged towards `start` ends up: between its neighbours, never over them.
    static func start(
        dragging line: NarrationLine, to start: TimeInterval, among lines: [NarrationLine],
        recordingDuration: TimeInterval
    ) -> TimeInterval {
        let others = lines.filter { $0.id != line.id }
        let earliest = others.filter { $0.at < line.at }.map(\.end).max() ?? 0
        let next = others.filter { $0.at > line.at }.map(\.at).min() ?? recordingDuration
        // A line that already needs more room than there is can still be moved within it.
        let latest = max(earliest, next - min(line.duration, next - line.at))
        return min(max(start, earliest), latest)
    }
}
